
export type Json = string | number | boolean | null | { [key: string]: Json | undefined } | Json[]

export type Database = {
  
  "graphql_public": {
          Tables: {
            [_ in never]: never
          }
          Views: {
            [_ in never]: never
          }
          Functions: {
            "graphql":
{ Args: { "extensions"?: Json,"operationName"?: string,"query"?: string,"variables"?: Json }; Returns: Json
                           }
          }
          Enums: {
            [_ in never]: never
          }
          CompositeTypes: {
            [_ in never]: never
          }
        },"public": {
          Tables: {
            "accessibility_requests": {
                  Row: {
                    "closed_at": string | null,"created_at": string,"id": string,"kind": string,"state": Database["public"]['Enums']["accessibility_request_state"],"submission": string
                  }
                  ComputedFields: never
                  Insert: {
                    "closed_at"?: string | null,"created_at"?: string,"id"?: string,"kind": string,"state"?: Database["public"]['Enums']["accessibility_request_state"],"submission": string
                  }
                  Update: {
                    "closed_at"?: string | null,"created_at"?: string,"id"?: string,"kind"?: string,"state"?: Database["public"]['Enums']["accessibility_request_state"],"submission"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "accessibility_requests_kind_fkey"
      columns: ["kind"]
isOneToOne: false
      referencedRelation: "venue_file_kinds"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "accessibility_requests_submission_fkey"
      columns: ["submission"]
isOneToOne: false
      referencedRelation: "submissions"
      referencedColumns: ["id"]
    }
                  ]
                },"assignments": {
                  Row: {
                    "approved": boolean,"approved_at": string | null,"compensation_requested_at": string | null,"completed": boolean,"confirmed_at": string | null,"created_at": string,"decline_reason": string | null,"decline_reason_id": string | null,"declined_at": string | null,"declined_by": string | null,"due_at": string | null,"id": string,"offer": boolean,"preferenceid": string | null,"role": string,"scholar": string,"submission": string,"venue": string
                  }
                  ComputedFields: never
                  Insert: {
                    "approved"?: boolean,"approved_at"?: string | null,"compensation_requested_at"?: string | null,"completed"?: boolean,"confirmed_at"?: string | null,"created_at"?: string,"decline_reason"?: string | null,"decline_reason_id"?: string | null,"declined_at"?: string | null,"declined_by"?: string | null,"due_at"?: string | null,"id"?: string,"offer"?: boolean,"preferenceid"?: string | null,"role": string,"scholar": string,"submission": string,"venue": string
                  }
                  Update: {
                    "approved"?: boolean,"approved_at"?: string | null,"compensation_requested_at"?: string | null,"completed"?: boolean,"confirmed_at"?: string | null,"created_at"?: string,"decline_reason"?: string | null,"decline_reason_id"?: string | null,"declined_at"?: string | null,"declined_by"?: string | null,"due_at"?: string | null,"id"?: string,"offer"?: boolean,"preferenceid"?: string | null,"role"?: string,"scholar"?: string,"submission"?: string,"venue"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "assignments_decline_reason_id_fkey"
      columns: ["decline_reason_id"]
isOneToOne: false
      referencedRelation: "decline_reasons"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "assignments_declined_by_fkey"
      columns: ["declined_by"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "assignments_preferenceid_fkey"
      columns: ["preferenceid"]
isOneToOne: false
      referencedRelation: "preference_levels"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "assignments_role_fkey"
      columns: ["role"]
isOneToOne: false
      referencedRelation: "roles"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "assignments_scholar_fkey"
      columns: ["scholar"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "assignments_submission_fkey"
      columns: ["submission"]
isOneToOne: false
      referencedRelation: "submissions"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "assignments_venue_fkey"
      columns: ["venue"]
isOneToOne: false
      referencedRelation: "venues"
      referencedColumns: ["id"]
    }
                  ]
                },"audit_log": {
                  Row: {
                    "actor": string | null,"after": Json | null,"at": string,"before": Json | null,"op": string,"row_id": string | null,"seq": number,"tbl": string,"xid": unknown
                  }
                  ComputedFields: never
                  Insert: {
                    "actor"?: string | null,"after"?: Json | null,"at"?: string,"before"?: Json | null,"op": string,"row_id"?: string | null,"seq"?: never,"tbl": string,"xid"?: unknown
                  }
                  Update: {
                    "actor"?: string | null,"after"?: Json | null,"at"?: string,"before"?: Json | null,"op"?: string,"row_id"?: string | null,"seq"?: never,"tbl"?: string,"xid"?: unknown
                  }
                  Relationships: [
                    
                  ]
                },"author_change_requests": {
                  Row: {
                    "created_at": string,"decided_at": string | null,"decider": string | null,"id": string,"people": NonNullable<Json>,"previous": NonNullable<Json>,"proposer": string | null,"reason": string,"response": string,"status": Database["public"]['Enums']["author_change_status"],"submission": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"decided_at"?: string | null,"decider"?: string | null,"id"?: string,"people": NonNullable<Json>,"previous": NonNullable<Json>,"proposer"?: string | null,"reason"?: string,"response"?: string,"status"?: Database["public"]['Enums']["author_change_status"],"submission": string
                  }
                  Update: {
                    "created_at"?: string,"decided_at"?: string | null,"decider"?: string | null,"id"?: string,"people"?: NonNullable<Json>,"previous"?: NonNullable<Json>,"proposer"?: string | null,"reason"?: string,"response"?: string,"status"?: Database["public"]['Enums']["author_change_status"],"submission"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "author_change_requests_decider_fkey"
      columns: ["decider"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "author_change_requests_proposer_fkey"
      columns: ["proposer"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "author_change_requests_submission_fkey"
      columns: ["submission"]
isOneToOne: false
      referencedRelation: "submissions"
      referencedColumns: ["id"]
    }
                  ]
                },"author_invitations": {
                  Row: {
                    "created_at": string,"email_id": string | null,"expires_at": string,"id": string,"person": string,"token_hash": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"email_id"?: string | null,"expires_at"?: string,"id"?: string,"person": string,"token_hash": string
                  }
                  Update: {
                    "created_at"?: string,"email_id"?: string | null,"expires_at"?: string,"id"?: string,"person"?: string,"token_hash"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "author_invitations_email_id_fkey"
      columns: ["email_id"]
isOneToOne: false
      referencedRelation: "emails"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "author_invitations_person_fkey"
      columns: ["person"]
isOneToOne: false
      referencedRelation: "submission_people"
      referencedColumns: ["id"]
    }
                  ]
                },"balance_snapshots": {
                  Row: {
                    "count": number,"currency": string,"scholar": string,"taken_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "count": number,"currency": string,"scholar": string,"taken_at": string
                  }
                  Update: {
                    "count"?: number,"currency"?: string,"scholar"?: string,"taken_at"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "balance_snapshots_currency_fkey"
      columns: ["currency"]
isOneToOne: false
      referencedRelation: "currencies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "balance_snapshots_scholar_fkey"
      columns: ["scholar"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    }
                  ]
                },"compensation": {
                  Row: {
                    "amount": number | null,"rationale": string,"role": string,"submission_type": string
                  }
                  ComputedFields: never
                  Insert: {
                    "amount"?: number | null,"rationale"?: string,"role": string,"submission_type": string
                  }
                  Update: {
                    "amount"?: number | null,"rationale"?: string,"role"?: string,"submission_type"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "compensation_role_fkey"
      columns: ["role"]
isOneToOne: false
      referencedRelation: "roles"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "compensation_submission_type_fkey"
      columns: ["submission_type"]
isOneToOne: false
      referencedRelation: "submission_types"
      referencedColumns: ["id"]
    }
                  ]
                },"conflicts": {
                  Row: {
                    "reason": string,"scholarid": string,"submissionid": string
                  }
                  ComputedFields: never
                  Insert: {
                    "reason"?: string,"scholarid": string,"submissionid": string
                  }
                  Update: {
                    "reason"?: string,"scholarid"?: string,"submissionid"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "conflicts_scholarid_fkey"
      columns: ["scholarid"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "conflicts_submissionid_fkey"
      columns: ["submissionid"]
isOneToOne: false
      referencedRelation: "submissions"
      referencedColumns: ["id"]
    }
                  ]
                },"currencies": {
                  Row: {
                    "description": string,"id": string,"merged_at": string | null,"merged_into": string | null,"merging": boolean,"minters": (string)[],"name": string,"target_max": number,"target_min": number
                  }
                  ComputedFields: never
                  Insert: {
                    "description"?: string,"id"?: string,"merged_at"?: string | null,"merged_into"?: string | null,"merging"?: boolean,"minters"?: (string)[],"name"?: string,"target_max"?: number,"target_min"?: number
                  }
                  Update: {
                    "description"?: string,"id"?: string,"merged_at"?: string | null,"merged_into"?: string | null,"merging"?: boolean,"minters"?: (string)[],"name"?: string,"target_max"?: number,"target_min"?: number
                  }
                  Relationships: [
                    {
      foreignKeyName: "currencies_merged_into_fkey"
      columns: ["merged_into"]
isOneToOne: false
      referencedRelation: "currencies"
      referencedColumns: ["id"]
    }
                  ]
                },"currency_digests": {
                  Row: {
                    "currency": string,"month": string,"scholar": string,"sent_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "currency": string,"month": string,"scholar": string,"sent_at"?: string
                  }
                  Update: {
                    "currency"?: string,"month"?: string,"scholar"?: string,"sent_at"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "currency_digests_currency_fkey"
      columns: ["currency"]
isOneToOne: false
      referencedRelation: "currencies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "currency_digests_scholar_fkey"
      columns: ["scholar"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    }
                  ]
                },"decision_drafts": {
                  Row: {
                    "decision": string | null,"id": string,"letter": string,"note": string,"revision": number,"submission": string,"updated_at": string,"writer": string
                  }
                  ComputedFields: never
                  Insert: {
                    "decision"?: string | null,"id"?: string,"letter"?: string,"note"?: string,"revision"?: number,"submission": string,"updated_at"?: string,"writer": string
                  }
                  Update: {
                    "decision"?: string | null,"id"?: string,"letter"?: string,"note"?: string,"revision"?: number,"submission"?: string,"updated_at"?: string,"writer"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "decision_drafts_decision_fkey"
      columns: ["decision"]
isOneToOne: false
      referencedRelation: "venue_decisions"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "decision_drafts_submission_fkey"
      columns: ["submission"]
isOneToOne: false
      referencedRelation: "submissions"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "decision_drafts_writer_fkey"
      columns: ["writer"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    }
                  ]
                },"decision_recommendations": {
                  Row: {
                    "created_at": string,"decision": string | null,"id": string,"letter": string,"name": string,"note": string,"outcome": Database["public"]['Enums']["decision_outcome"],"role": string | null,"role_name": string,"submission": string,"writer": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"decision"?: string | null,"id"?: string,"letter": string,"name": string,"note": string,"outcome": Database["public"]['Enums']["decision_outcome"],"role"?: string | null,"role_name": string,"submission": string,"writer"?: string | null
                  }
                  Update: {
                    "created_at"?: string,"decision"?: string | null,"id"?: string,"letter"?: string,"name"?: string,"note"?: string,"outcome"?: Database["public"]['Enums']["decision_outcome"],"role"?: string | null,"role_name"?: string,"submission"?: string,"writer"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "decision_recommendations_decision_fkey"
      columns: ["decision"]
isOneToOne: false
      referencedRelation: "venue_decisions"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "decision_recommendations_role_fkey"
      columns: ["role"]
isOneToOne: false
      referencedRelation: "roles"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "decision_recommendations_submission_fkey"
      columns: ["submission"]
isOneToOne: false
      referencedRelation: "submissions"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "decision_recommendations_writer_fkey"
      columns: ["writer"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    }
                  ]
                },"decline_reasons": {
                  Row: {
                    "created_at": string,"id": string,"rank": number,"text": string,"venueid": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"id"?: string,"rank": number,"text": string,"venueid": string
                  }
                  Update: {
                    "created_at"?: string,"id"?: string,"rank"?: number,"text"?: string,"venueid"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "decline_reasons_venueid_fkey"
      columns: ["venueid"]
isOneToOne: false
      referencedRelation: "venues"
      referencedColumns: ["id"]
    }
                  ]
                },"deleted_files": {
                  Row: {
                    "deleted_at": string,"id": string,"removable_at": string,"removed_at": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "deleted_at"?: string,"id": string,"removable_at": string,"removed_at"?: string | null
                  }
                  Update: {
                    "deleted_at"?: string,"id"?: string,"removable_at"?: string,"removed_at"?: string | null
                  }
                  Relationships: [
                    
                  ]
                },"email_authors": {
                  Row: {
                    "email": string,"scholar": string
                  }
                  ComputedFields: never
                  Insert: {
                    "email": string,"scholar": string
                  }
                  Update: {
                    "email"?: string,"scholar"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "email_authors_email_fkey"
      columns: ["email"]
isOneToOne: true
      referencedRelation: "emails"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "email_authors_scholar_fkey"
      columns: ["scholar"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    }
                  ]
                },"email_templates": {
                  Row: {
                    "event": string,"template": string
                  }
                  ComputedFields: never
                  Insert: {
                    "event": string,"template": string
                  }
                  Update: {
                    "event"?: string,"template"?: string
                  }
                  Relationships: [
                    
                  ]
                },"email_verifications": {
                  Row: {
                    "candidate_email": string,"created_at": string,"email_id": string | null,"expires_at": string,"scholar": string,"token_hash": string,"verified_at": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "candidate_email": string,"created_at"?: string,"email_id"?: string | null,"expires_at"?: string,"scholar": string,"token_hash": string,"verified_at"?: string | null
                  }
                  Update: {
                    "candidate_email"?: string,"created_at"?: string,"email_id"?: string | null,"expires_at"?: string,"scholar"?: string,"token_hash"?: string,"verified_at"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "email_verifications_email_fkey"
      columns: ["email_id"]
isOneToOne: false
      referencedRelation: "emails"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "email_verifications_scholar_fkey"
      columns: ["scholar"]
isOneToOne: true
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    }
                  ]
                },"emails": {
                  Row: {
                    "args": NonNullable<Json>,"cc": (string)[] | null,"delivery": string | null,"delivery_at": string | null,"delivery_detail": string | null,"email": string,"event": string,"id": string,"message": string | null,"reply_to": string | null,"request_id": number | null,"scholar": string | null,"sender": string | null,"subject": string | null,"time_sent": string,"venue": string | null,"wording": Json | null
                  }
                  ComputedFields: never
                  Insert: {
                    "args"?: NonNullable<Json>,"cc"?: (string)[] | null,"delivery"?: string | null,"delivery_at"?: string | null,"delivery_detail"?: string | null,"email": string,"event": string,"id"?: string,"message"?: string | null,"reply_to"?: string | null,"request_id"?: number | null,"scholar"?: string | null,"sender"?: string | null,"subject"?: string | null,"time_sent"?: string,"venue"?: string | null,"wording"?: Json | null
                  }
                  Update: {
                    "args"?: NonNullable<Json>,"cc"?: (string)[] | null,"delivery"?: string | null,"delivery_at"?: string | null,"delivery_detail"?: string | null,"email"?: string,"event"?: string,"id"?: string,"message"?: string | null,"reply_to"?: string | null,"request_id"?: number | null,"scholar"?: string | null,"sender"?: string | null,"subject"?: string | null,"time_sent"?: string,"venue"?: string | null,"wording"?: Json | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "emails_scholar_fkey"
      columns: ["scholar"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "emails_sender_fkey"
      columns: ["sender"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "emails_venue_fkey"
      columns: ["venue"]
isOneToOne: false
      referencedRelation: "venues"
      referencedColumns: ["id"]
    }
                  ]
                },"erasures": {
                  Row: {
                    "completed_at": string | null,"id": string,"note": string | null,"requested_at": string,"subject": string
                  }
                  ComputedFields: never
                  Insert: {
                    "completed_at"?: string | null,"id"?: string,"note"?: string | null,"requested_at"?: string,"subject": string
                  }
                  Update: {
                    "completed_at"?: string | null,"id"?: string,"note"?: string | null,"requested_at"?: string,"subject"?: string
                  }
                  Relationships: [
                    
                  ]
                },"exchanges": {
                  Row: {
                    "amount_from": number,"amount_to": number,"approvers": (string)[],"currency_from": string,"currency_to": string,"decided_at": string | null,"decided_by": string | null,"decline_reason": string | null,"end_reason": string | null,"ended_at": string | null,"ended_by": string | null,"id": string,"kind": Database["public"]['Enums']["exchange_kind"],"note": string,"proposed": string,"proposer": string,"reminded": string | null,"replaces": string | null,"status": Database["public"]['Enums']["exchange_status"]
                  }
                  ComputedFields: never
                  Insert: {
                    "amount_from": number,"amount_to": number,"approvers"?: (string)[],"currency_from": string,"currency_to": string,"decided_at"?: string | null,"decided_by"?: string | null,"decline_reason"?: string | null,"end_reason"?: string | null,"ended_at"?: string | null,"ended_by"?: string | null,"id"?: string,"kind"?: Database["public"]['Enums']["exchange_kind"],"note"?: string,"proposed"?: string,"proposer": string,"reminded"?: string | null,"replaces"?: string | null,"status"?: Database["public"]['Enums']["exchange_status"]
                  }
                  Update: {
                    "amount_from"?: number,"amount_to"?: number,"approvers"?: (string)[],"currency_from"?: string,"currency_to"?: string,"decided_at"?: string | null,"decided_by"?: string | null,"decline_reason"?: string | null,"end_reason"?: string | null,"ended_at"?: string | null,"ended_by"?: string | null,"id"?: string,"kind"?: Database["public"]['Enums']["exchange_kind"],"note"?: string,"proposed"?: string,"proposer"?: string,"reminded"?: string | null,"replaces"?: string | null,"status"?: Database["public"]['Enums']["exchange_status"]
                  }
                  Relationships: [
                    {
      foreignKeyName: "exchanges_currency_from_fkey"
      columns: ["currency_from"]
isOneToOne: false
      referencedRelation: "currencies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "exchanges_currency_to_fkey"
      columns: ["currency_to"]
isOneToOne: false
      referencedRelation: "currencies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "exchanges_proposer_fkey"
      columns: ["proposer"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "exchanges_replaces_fkey"
      columns: ["replaces"]
isOneToOne: false
      referencedRelation: "exchanges"
      referencedColumns: ["id"]
    }
                  ]
                },"extension_requests": {
                  Row: {
                    "answered_at": string | null,"assignment": string,"created_at": string,"due_at": string,"id": string,"reason": string,"status": Database["public"]['Enums']["extension_status"]
                  }
                  ComputedFields: never
                  Insert: {
                    "answered_at"?: string | null,"assignment": string,"created_at"?: string,"due_at": string,"id"?: string,"reason"?: string,"status"?: Database["public"]['Enums']["extension_status"]
                  }
                  Update: {
                    "answered_at"?: string | null,"assignment"?: string,"created_at"?: string,"due_at"?: string,"id"?: string,"reason"?: string,"status"?: Database["public"]['Enums']["extension_status"]
                  }
                  Relationships: [
                    {
      foreignKeyName: "extension_requests_assignment_fkey"
      columns: ["assignment"]
isOneToOne: false
      referencedRelation: "assignments"
      referencedColumns: ["id"]
    }
                  ]
                },"file_downloads": {
                  Row: {
                    "at": string,"file": string,"id": string,"scholar": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "at"?: string,"file": string,"id"?: string,"scholar"?: string | null
                  }
                  Update: {
                    "at"?: string,"file"?: string,"id"?: string,"scholar"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "file_downloads_file_fkey"
      columns: ["file"]
isOneToOne: false
      referencedRelation: "submission_files"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "file_downloads_scholar_fkey"
      columns: ["scholar"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    }
                  ]
                },"notification_preferences": {
                  Row: {
                    "default_on": boolean,"key": string
                  }
                  ComputedFields: never
                  Insert: {
                    "default_on"?: boolean,"key": string
                  }
                  Update: {
                    "default_on"?: boolean,"key"?: string
                  }
                  Relationships: [
                    
                  ]
                },"notification_settings": {
                  Row: {
                    "created_at": string,"enabled": boolean,"event": string,"scholar": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"enabled": boolean,"event": string,"scholar": string
                  }
                  Update: {
                    "created_at"?: string,"enabled"?: boolean,"event"?: string,"scholar"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "notification_settings_event_fkey"
      columns: ["event"]
isOneToOne: false
      referencedRelation: "notification_preferences"
      referencedColumns: ["key"]
    },{
      foreignKeyName: "notification_settings_scholar_fkey"
      columns: ["scholar"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    }
                  ]
                },"offer_expertise": {
                  Row: {
                    "assignment": string,"created_at": string,"expertise": string
                  }
                  ComputedFields: never
                  Insert: {
                    "assignment": string,"created_at"?: string,"expertise": string
                  }
                  Update: {
                    "assignment"?: string,"created_at"?: string,"expertise"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "offer_expertise_assignment_fkey"
      columns: ["assignment"]
isOneToOne: true
      referencedRelation: "assignments"
      referencedColumns: ["id"]
    }
                  ]
                },"optional_emails": {
                  Row: {
                    "event": string,"preference": string
                  }
                  ComputedFields: never
                  Insert: {
                    "event": string,"preference": string
                  }
                  Update: {
                    "event"?: string,"preference"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "optional_emails_preference_fkey"
      columns: ["preference"]
isOneToOne: false
      referencedRelation: "notification_preferences"
      referencedColumns: ["key"]
    }
                  ]
                },"orcid_profiles": {
                  Row: {
                    "education_organization": string | null,"education_role": string | null,"education_year": number | null,"employment_department": string | null,"employment_organization": string | null,"employment_role": string | null,"fetch_attempted_at": string,"fetch_detail": string | null,"fetch_failures": number,"fetch_rate_limited_at": string | null,"fetch_status": string,"fetched_at": string | null,"keywords": (string)[],"links": NonNullable<Json>,"orcid": string,"scholar": string,"work_count": number | null,"work_first_year": number | null,"work_journals": NonNullable<Json>,"work_last_year": number | null,"works": NonNullable<Json>,"works_fetched_at": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "education_organization"?: string | null,"education_role"?: string | null,"education_year"?: number | null,"employment_department"?: string | null,"employment_organization"?: string | null,"employment_role"?: string | null,"fetch_attempted_at"?: string,"fetch_detail"?: string | null,"fetch_failures"?: number,"fetch_rate_limited_at"?: string | null,"fetch_status"?: string,"fetched_at"?: string | null,"keywords"?: (string)[],"links"?: NonNullable<Json>,"orcid": string,"scholar": string,"work_count"?: number | null,"work_first_year"?: number | null,"work_journals"?: NonNullable<Json>,"work_last_year"?: number | null,"works"?: NonNullable<Json>,"works_fetched_at"?: string | null
                  }
                  Update: {
                    "education_organization"?: string | null,"education_role"?: string | null,"education_year"?: number | null,"employment_department"?: string | null,"employment_organization"?: string | null,"employment_role"?: string | null,"fetch_attempted_at"?: string,"fetch_detail"?: string | null,"fetch_failures"?: number,"fetch_rate_limited_at"?: string | null,"fetch_status"?: string,"fetched_at"?: string | null,"keywords"?: (string)[],"links"?: NonNullable<Json>,"orcid"?: string,"scholar"?: string,"work_count"?: number | null,"work_first_year"?: number | null,"work_journals"?: NonNullable<Json>,"work_last_year"?: number | null,"works"?: NonNullable<Json>,"works_fetched_at"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "orcid_profiles_scholar_fkey"
      columns: ["scholar"]
isOneToOne: true
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    }
                  ]
                },"paper_conversations": {
                  Row: {
                    "created_at": string,"id": string,"kind": Database["public"]['Enums']["paper_conversation_kind"],"label": string | null,"reviewer": string | null,"role": string | null,"role_name": string | null,"submission": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"id"?: string,"kind": Database["public"]['Enums']["paper_conversation_kind"],"label"?: string | null,"reviewer"?: string | null,"role"?: string | null,"role_name"?: string | null,"submission": string
                  }
                  Update: {
                    "created_at"?: string,"id"?: string,"kind"?: Database["public"]['Enums']["paper_conversation_kind"],"label"?: string | null,"reviewer"?: string | null,"role"?: string | null,"role_name"?: string | null,"submission"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "paper_conversations_label_fkey"
      columns: ["label"]
isOneToOne: false
      referencedRelation: "reviewer_labels"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "paper_conversations_reviewer_fkey"
      columns: ["reviewer"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "paper_conversations_role_fkey"
      columns: ["role"]
isOneToOne: false
      referencedRelation: "roles"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "paper_conversations_submission_fkey"
      columns: ["submission"]
isOneToOne: false
      referencedRelation: "submissions"
      referencedColumns: ["id"]
    }
                  ]
                },"paper_message_reads": {
                  Row: {
                    "conversation": string,"read_to": string | null,"scholar": string,"told_to": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "conversation": string,"read_to"?: string | null,"scholar": string,"told_to"?: string | null
                  }
                  Update: {
                    "conversation"?: string,"read_to"?: string | null,"scholar"?: string,"told_to"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "paper_message_reads_conversation_fkey"
      columns: ["conversation"]
isOneToOne: false
      referencedRelation: "paper_conversations"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "paper_message_reads_scholar_fkey"
      columns: ["scholar"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    }
                  ]
                },"paper_messages": {
                  Row: {
                    "body": string,"conversation": string,"created_at": string,"edited_at": string | null,"hidden_at": string | null,"id": string,"label": string | null,"named": boolean,"role_name": string | null,"side": Database["public"]['Enums']["paper_message_side"],"told": boolean,"withdrawn_at": string | null,"writer": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "body": string,"conversation": string,"created_at"?: string,"edited_at"?: string | null,"hidden_at"?: string | null,"id"?: string,"label"?: string | null,"named"?: boolean,"role_name"?: string | null,"side": Database["public"]['Enums']["paper_message_side"],"told"?: boolean,"withdrawn_at"?: string | null,"writer"?: string | null
                  }
                  Update: {
                    "body"?: string,"conversation"?: string,"created_at"?: string,"edited_at"?: string | null,"hidden_at"?: string | null,"id"?: string,"label"?: string | null,"named"?: boolean,"role_name"?: string | null,"side"?: Database["public"]['Enums']["paper_message_side"],"told"?: boolean,"withdrawn_at"?: string | null,"writer"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "paper_messages_conversation_fkey"
      columns: ["conversation"]
isOneToOne: false
      referencedRelation: "paper_conversations"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "paper_messages_label_fkey"
      columns: ["label"]
isOneToOne: false
      referencedRelation: "reviewer_labels"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "paper_messages_writer_fkey"
      columns: ["writer"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    }
                  ]
                },"preference_levels": {
                  Row: {
                    "created_at": string,"id": string,"label": string,"rank": number,"venueid": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"id"?: string,"label": string,"rank": number,"venueid": string
                  }
                  Update: {
                    "created_at"?: string,"id"?: string,"label"?: string,"rank"?: number,"venueid"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "preference_levels_venueid_fkey"
      columns: ["venueid"]
isOneToOne: false
      referencedRelation: "venues"
      referencedColumns: ["id"]
    }
                  ]
                },"proposals": {
                  Row: {
                    "census": number,"currency": string | null,"editors": (string)[],"id": string,"minters": (string)[],"payment_free": boolean,"title": string,"url": string,"venue": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "census": number,"currency"?: string | null,"editors"?: (string)[],"id"?: string,"minters"?: (string)[],"payment_free"?: boolean,"title"?: string,"url"?: string,"venue"?: string | null
                  }
                  Update: {
                    "census"?: number,"currency"?: string | null,"editors"?: (string)[],"id"?: string,"minters"?: (string)[],"payment_free"?: boolean,"title"?: string,"url"?: string,"venue"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "proposals_currency_fkey"
      columns: ["currency"]
isOneToOne: false
      referencedRelation: "currencies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "proposals_venue_fkey"
      columns: ["venue"]
isOneToOne: false
      referencedRelation: "venues"
      referencedColumns: ["id"]
    }
                  ]
                },"reconciliations": {
                  Row: {
                    "duration_ms": number | null,"id": string,"ok": boolean,"ran_at": string,"result": NonNullable<Json>
                  }
                  ComputedFields: never
                  Insert: {
                    "duration_ms"?: number | null,"id"?: string,"ok": boolean,"ran_at"?: string,"result": NonNullable<Json>
                  }
                  Update: {
                    "duration_ms"?: number | null,"id"?: string,"ok"?: boolean,"ran_at"?: string,"result"?: NonNullable<Json>
                  }
                  Relationships: [
                    
                  ]
                },"released_decisions": {
                  Row: {
                    "created_at": string,"decider": string | null,"due_at": string | null,"id": number,"letter": string,"name": string,"outcome": Database["public"]['Enums']["decision_outcome"],"reason": string | null,"reviewers_see": Database["public"]['Enums']["decision_sharing"],"revision_cost": number | null,"revision_type": string | null,"submission": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"decider"?: string | null,"due_at"?: string | null,"id"?: never,"letter": string,"name": string,"outcome": Database["public"]['Enums']["decision_outcome"],"reason"?: string | null,"reviewers_see": Database["public"]['Enums']["decision_sharing"],"revision_cost"?: number | null,"revision_type"?: string | null,"submission": string
                  }
                  Update: {
                    "created_at"?: string,"decider"?: string | null,"due_at"?: string | null,"id"?: never,"letter"?: string,"name"?: string,"outcome"?: Database["public"]['Enums']["decision_outcome"],"reason"?: string | null,"reviewers_see"?: Database["public"]['Enums']["decision_sharing"],"revision_cost"?: number | null,"revision_type"?: string | null,"submission"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "released_decisions_decider_fkey"
      columns: ["decider"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "released_decisions_revision_type_fkey"
      columns: ["revision_type"]
isOneToOne: false
      referencedRelation: "submission_types"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "released_decisions_submission_fkey"
      columns: ["submission"]
isOneToOne: false
      referencedRelation: "submissions"
      referencedColumns: ["id"]
    }
                  ]
                },"released_reviews": {
                  Row: {
                    "decision": number,"version": string
                  }
                  ComputedFields: never
                  Insert: {
                    "decision": number,"version": string
                  }
                  Update: {
                    "decision"?: number,"version"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "released_reviews_decision_fkey"
      columns: ["decision"]
isOneToOne: false
      referencedRelation: "released_decisions"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "released_reviews_version_fkey"
      columns: ["version"]
isOneToOne: false
      referencedRelation: "review_versions"
      referencedColumns: ["id"]
    }
                  ]
                },"review_answers": {
                  Row: {
                    "answer": string,"audience": Database["public"]['Enums']["review_audience"],"kind": Database["public"]['Enums']["review_question_kind"],"position": number,"prompt": string,"question": string,"rank": number | null,"version": string
                  }
                  ComputedFields: never
                  Insert: {
                    "answer": string,"audience": Database["public"]['Enums']["review_audience"],"kind": Database["public"]['Enums']["review_question_kind"],"position": number,"prompt": string,"question": string,"rank"?: number | null,"version": string
                  }
                  Update: {
                    "answer"?: string,"audience"?: Database["public"]['Enums']["review_audience"],"kind"?: Database["public"]['Enums']["review_question_kind"],"position"?: number,"prompt"?: string,"question"?: string,"rank"?: number | null,"version"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "review_answers_version_fkey"
      columns: ["version"]
isOneToOne: false
      referencedRelation: "review_versions"
      referencedColumns: ["id"]
    }
                  ]
                },"review_decisions": {
                  Row: {
                    "created_at": string,"decider": string | null,"id": number,"message": string,"outcome": Database["public"]['Enums']["review_outcome"],"paid": boolean,"review": string,"version": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"decider"?: string | null,"id"?: never,"message"?: string,"outcome": Database["public"]['Enums']["review_outcome"],"paid": boolean,"review": string,"version": string
                  }
                  Update: {
                    "created_at"?: string,"decider"?: string | null,"id"?: never,"message"?: string,"outcome"?: Database["public"]['Enums']["review_outcome"],"paid"?: boolean,"review"?: string,"version"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "review_decisions_decider_fkey"
      columns: ["decider"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "review_decisions_review_fkey"
      columns: ["review"]
isOneToOne: false
      referencedRelation: "reviews"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "review_decisions_version_fkey"
      columns: ["version"]
isOneToOne: false
      referencedRelation: "review_versions"
      referencedColumns: ["id"]
    }
                  ]
                },"review_invitation_links": {
                  Row: {
                    "created_at": string,"email_id": string | null,"id": string,"invitation": string,"token_hash": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"email_id"?: string | null,"id"?: string,"invitation": string,"token_hash": string
                  }
                  Update: {
                    "created_at"?: string,"email_id"?: string | null,"id"?: string,"invitation"?: string,"token_hash"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "review_invitation_links_email_id_fkey"
      columns: ["email_id"]
isOneToOne: false
      referencedRelation: "emails"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "review_invitation_links_invitation_fkey"
      columns: ["invitation"]
isOneToOne: false
      referencedRelation: "review_invitations"
      referencedColumns: ["id"]
    }
                  ]
                },"review_invitations": {
                  Row: {
                    "answered_at": string | null,"created_at": string,"due_at": string,"email": string | null,"id": string,"inviter": string | null,"name": string,"note": string,"reminded_at": string | null,"reminder": Json | null,"reminder_off": boolean,"reminder_writer": string | null,"reply_by": string,"role": string,"scholar": string | null,"status": Database["public"]['Enums']["review_invitation_status"],"submission": string
                  }
                  ComputedFields: never
                  Insert: {
                    "answered_at"?: string | null,"created_at"?: string,"due_at": string,"email"?: string | null,"id"?: string,"inviter"?: string | null,"name"?: string,"note"?: string,"reminded_at"?: string | null,"reminder"?: Json | null,"reminder_off"?: boolean,"reminder_writer"?: string | null,"reply_by": string,"role": string,"scholar"?: string | null,"status"?: Database["public"]['Enums']["review_invitation_status"],"submission": string
                  }
                  Update: {
                    "answered_at"?: string | null,"created_at"?: string,"due_at"?: string,"email"?: string | null,"id"?: string,"inviter"?: string | null,"name"?: string,"note"?: string,"reminded_at"?: string | null,"reminder"?: Json | null,"reminder_off"?: boolean,"reminder_writer"?: string | null,"reply_by"?: string,"role"?: string,"scholar"?: string | null,"status"?: Database["public"]['Enums']["review_invitation_status"],"submission"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "review_invitations_inviter_fkey"
      columns: ["inviter"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "review_invitations_reminder_writer_fkey"
      columns: ["reminder_writer"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "review_invitations_role_fkey"
      columns: ["role"]
isOneToOne: false
      referencedRelation: "roles"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "review_invitations_scholar_fkey"
      columns: ["scholar"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "review_invitations_submission_fkey"
      columns: ["submission"]
isOneToOne: false
      referencedRelation: "submissions"
      referencedColumns: ["id"]
    }
                  ]
                },"review_questions": {
                  Row: {
                    "audience": Database["public"]['Enums']["review_audience"],"created_at": string,"help": string,"id": string,"kind": Database["public"]['Enums']["review_question_kind"],"options": (string)[],"prompt": string,"rank": number,"required": boolean,"roleid": string,"submission_types": (string)[],"venueid": string,"word_limit": number | null
                  }
                  ComputedFields: never
                  Insert: {
                    "audience"?: Database["public"]['Enums']["review_audience"],"created_at"?: string,"help"?: string,"id"?: string,"kind": Database["public"]['Enums']["review_question_kind"],"options"?: (string)[],"prompt": string,"rank": number,"required"?: boolean,"roleid": string,"submission_types"?: (string)[],"venueid": string,"word_limit"?: number | null
                  }
                  Update: {
                    "audience"?: Database["public"]['Enums']["review_audience"],"created_at"?: string,"help"?: string,"id"?: string,"kind"?: Database["public"]['Enums']["review_question_kind"],"options"?: (string)[],"prompt"?: string,"rank"?: number,"required"?: boolean,"roleid"?: string,"submission_types"?: (string)[],"venueid"?: string,"word_limit"?: number | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "review_questions_role_fkey"
      columns: ["roleid","venueid"]
isOneToOne: false
      referencedRelation: "roles"
      referencedColumns: ["id","venueid"]
    },{
      foreignKeyName: "review_questions_venueid_fkey"
      columns: ["venueid"]
isOneToOne: false
      referencedRelation: "venues"
      referencedColumns: ["id"]
    }
                  ]
                },"review_reminders": {
                  Row: {
                    "assignment": string,"kind": Database["public"]['Enums']["review_reminder_kind"],"message": Json | null,"off": boolean,"sent_at": string | null,"since": string,"writer": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "assignment": string,"kind": Database["public"]['Enums']["review_reminder_kind"],"message"?: Json | null,"off"?: boolean,"sent_at"?: string | null,"since"?: string,"writer"?: string | null
                  }
                  Update: {
                    "assignment"?: string,"kind"?: Database["public"]['Enums']["review_reminder_kind"],"message"?: Json | null,"off"?: boolean,"sent_at"?: string | null,"since"?: string,"writer"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "review_reminders_assignment_fkey"
      columns: ["assignment"]
isOneToOne: false
      referencedRelation: "assignments"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "review_reminders_writer_fkey"
      columns: ["writer"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    }
                  ]
                },"review_versions": {
                  Row: {
                    "id": string,"review": string,"submitted_at": string,"version": number
                  }
                  ComputedFields: never
                  Insert: {
                    "id"?: string,"review": string,"submitted_at"?: string,"version": number
                  }
                  Update: {
                    "id"?: string,"review"?: string,"submitted_at"?: string,"version"?: number
                  }
                  Relationships: [
                    {
      foreignKeyName: "review_versions_review_fkey"
      columns: ["review"]
isOneToOne: false
      referencedRelation: "reviews"
      referencedColumns: ["id"]
    }
                  ]
                },"reviewer_labels": {
                  Row: {
                    "id": string,"item": number,"label_set": Database["public"]['Enums']["reviewer_label_set"],"scholar": string | null,"submission": string
                  }
                  ComputedFields: never
                  Insert: {
                    "id"?: string,"item": number,"label_set": Database["public"]['Enums']["reviewer_label_set"],"scholar"?: string | null,"submission": string
                  }
                  Update: {
                    "id"?: string,"item"?: number,"label_set"?: Database["public"]['Enums']["reviewer_label_set"],"scholar"?: string | null,"submission"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "reviewer_labels_scholar_fkey"
      columns: ["scholar"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "reviewer_labels_submission_fkey"
      columns: ["submission"]
isOneToOne: false
      referencedRelation: "submissions"
      referencedColumns: ["id"]
    }
                  ]
                },"reviews": {
                  Row: {
                    "assignment": string | null,"created_at": string,"draft": NonNullable<Json>,"form": NonNullable<Json>,"id": string,"label": string | null,"named": boolean,"named_to_authors": boolean,"revision": number,"role": string | null,"role_name": string,"scholar": string | null,"separate": boolean,"submission": string,"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "assignment"?: string | null,"created_at"?: string,"draft"?: NonNullable<Json>,"form": NonNullable<Json>,"id"?: string,"label"?: string | null,"named"?: boolean,"named_to_authors"?: boolean,"revision"?: number,"role"?: string | null,"role_name": string,"scholar"?: string | null,"separate"?: boolean,"submission": string,"updated_at"?: string
                  }
                  Update: {
                    "assignment"?: string | null,"created_at"?: string,"draft"?: NonNullable<Json>,"form"?: NonNullable<Json>,"id"?: string,"label"?: string | null,"named"?: boolean,"named_to_authors"?: boolean,"revision"?: number,"role"?: string | null,"role_name"?: string,"scholar"?: string | null,"separate"?: boolean,"submission"?: string,"updated_at"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "reviews_assignment_fkey"
      columns: ["assignment"]
isOneToOne: false
      referencedRelation: "assignments"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "reviews_label_fkey"
      columns: ["label"]
isOneToOne: false
      referencedRelation: "reviewer_labels"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "reviews_role_fkey"
      columns: ["role"]
isOneToOne: false
      referencedRelation: "roles"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "reviews_scholar_fkey"
      columns: ["scholar"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "reviews_submission_fkey"
      columns: ["submission"]
isOneToOne: false
      referencedRelation: "submissions"
      referencedColumns: ["id"]
    }
                  ]
                },"roles": {
                  Row: {
                    "anonymous_authors": boolean,"approver": string | null,"decision_part": Database["public"]['Enums']["decision_part"],"description": string,"desired_assignments": number,"due_days": number,"id": string,"invited": boolean,"max_offers": number | null,"name": string,"people_needed": number,"priority": number,"shares_compensation": boolean,"takes_offers": boolean,"venueid": string,"volunteer_visibility": Database["public"]['Enums']["volunteer_visibility"]
                  }
                  ComputedFields: never
                  Insert: {
                    "anonymous_authors"?: boolean,"approver"?: string | null,"decision_part"?: Database["public"]['Enums']["decision_part"],"description"?: string,"desired_assignments"?: number,"due_days"?: number,"id"?: string,"invited": boolean,"max_offers"?: number | null,"name"?: string,"people_needed"?: number,"priority"?: number,"shares_compensation"?: boolean,"takes_offers"?: boolean,"venueid": string,"volunteer_visibility"?: Database["public"]['Enums']["volunteer_visibility"]
                  }
                  Update: {
                    "anonymous_authors"?: boolean,"approver"?: string | null,"decision_part"?: Database["public"]['Enums']["decision_part"],"description"?: string,"desired_assignments"?: number,"due_days"?: number,"id"?: string,"invited"?: boolean,"max_offers"?: number | null,"name"?: string,"people_needed"?: number,"priority"?: number,"shares_compensation"?: boolean,"takes_offers"?: boolean,"venueid"?: string,"volunteer_visibility"?: Database["public"]['Enums']["volunteer_visibility"]
                  }
                  Relationships: [
                    {
      foreignKeyName: "roles_approver_fkey"
      columns: ["approver"]
isOneToOne: false
      referencedRelation: "roles"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "roles_venueid_fkey"
      columns: ["venueid"]
isOneToOne: false
      referencedRelation: "venues"
      referencedColumns: ["id"]
    }
                  ]
                },"scholars": {
                  Row: {
                    "available": boolean,"created_at": string,"email": string | null,"id": string,"methods": string,"name": string | null,"orcid": string | null,"status": string,"status_reminder_time": string | null,"status_time": string | null,"steward": boolean,"topics": string
                  }
                  ComputedFields: never
                  Insert: {
                    "available"?: boolean,"created_at"?: string,"email"?: string | null,"id": string,"methods"?: string,"name"?: string | null,"orcid"?: string | null,"status"?: string,"status_reminder_time"?: string | null,"status_time"?: string | null,"steward"?: boolean,"topics"?: string
                  }
                  Update: {
                    "available"?: boolean,"created_at"?: string,"email"?: string | null,"id"?: string,"methods"?: string,"name"?: string | null,"orcid"?: string | null,"status"?: string,"status_reminder_time"?: string | null,"status_time"?: string | null,"steward"?: boolean,"topics"?: string
                  }
                  Relationships: [
                    
                  ]
                },"submission_answers": {
                  Row: {
                    "answer": string,"audience": Database["public"]['Enums']["submission_question_audience"],"id": string,"kind": Database["public"]['Enums']["submission_question_kind"],"prompt": string,"question": string | null,"rank": number,"submission": string
                  }
                  ComputedFields: never
                  Insert: {
                    "answer": string,"audience": Database["public"]['Enums']["submission_question_audience"],"id"?: string,"kind": Database["public"]['Enums']["submission_question_kind"],"prompt": string,"question"?: string | null,"rank": number,"submission": string
                  }
                  Update: {
                    "answer"?: string,"audience"?: Database["public"]['Enums']["submission_question_audience"],"id"?: string,"kind"?: Database["public"]['Enums']["submission_question_kind"],"prompt"?: string,"question"?: string | null,"rank"?: number,"submission"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "submission_answers_question_fkey"
      columns: ["question"]
isOneToOne: false
      referencedRelation: "submission_questions"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "submission_answers_submission_fkey"
      columns: ["submission"]
isOneToOne: false
      referencedRelation: "submissions"
      referencedColumns: ["id"]
    }
                  ]
                },"submission_checks": {
                  Row: {
                    "checked_at": string | null,"checker": string | null,"revision": number,"submission": string,"ticked": (string)[]
                  }
                  ComputedFields: never
                  Insert: {
                    "checked_at"?: string | null,"checker"?: string | null,"revision"?: number,"submission": string,"ticked"?: (string)[]
                  }
                  Update: {
                    "checked_at"?: string | null,"checker"?: string | null,"revision"?: number,"submission"?: string,"ticked"?: (string)[]
                  }
                  Relationships: [
                    {
      foreignKeyName: "submission_checks_checker_fkey"
      columns: ["checker"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "submission_checks_submission_fkey"
      columns: ["submission"]
isOneToOne: true
      referencedRelation: "submissions"
      referencedColumns: ["id"]
    }
                  ]
                },"submission_drafts": {
                  Row: {
                    "abstract": string,"answers": NonNullable<Json>,"created_at": string,"creator": string,"expertise": string,"id": string,"note": string,"people": NonNullable<Json>,"previous": string | null,"revision": number,"submission_type": string | null,"title": string,"updated_at": string,"venue": string
                  }
                  ComputedFields: never
                  Insert: {
                    "abstract"?: string,"answers"?: NonNullable<Json>,"created_at"?: string,"creator": string,"expertise"?: string,"id"?: string,"note"?: string,"people"?: NonNullable<Json>,"previous"?: string | null,"revision"?: number,"submission_type"?: string | null,"title"?: string,"updated_at"?: string,"venue": string
                  }
                  Update: {
                    "abstract"?: string,"answers"?: NonNullable<Json>,"created_at"?: string,"creator"?: string,"expertise"?: string,"id"?: string,"note"?: string,"people"?: NonNullable<Json>,"previous"?: string | null,"revision"?: number,"submission_type"?: string | null,"title"?: string,"updated_at"?: string,"venue"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "submission_drafts_creator_fkey"
      columns: ["creator"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "submission_drafts_previous_fkey"
      columns: ["previous"]
isOneToOne: false
      referencedRelation: "submissions"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "submission_drafts_submission_type_fkey"
      columns: ["submission_type"]
isOneToOne: false
      referencedRelation: "submission_types"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "submission_drafts_venue_fkey"
      columns: ["venue"]
isOneToOne: false
      referencedRelation: "venues"
      referencedColumns: ["id"]
    }
                  ]
                },"submission_files": {
                  Row: {
                    "acknowledged_at": string | null,"alternative": boolean,"created_at": string,"draft": string | null,"format": Database["public"]['Enums']["file_format"],"id": string,"kind": string,"original_name": string,"ready_at": string | null,"sha256": string | null,"size": number,"state": Database["public"]['Enums']["file_state"],"submission": string | null,"uploader": string | null,"version": number,"_can_open_file": boolean | null,"_file_name": string | null
                  }
                  ComputedFields: "_can_open_file" | "_file_name"
                  Insert: {
                    "acknowledged_at"?: string | null,"alternative"?: boolean,"created_at"?: string,"draft"?: string | null,"format": Database["public"]['Enums']["file_format"],"id"?: string,"kind": string,"original_name": string,"ready_at"?: string | null,"sha256"?: string | null,"size": number,"state"?: Database["public"]['Enums']["file_state"],"submission"?: string | null,"uploader"?: string | null,"version"?: number
                  }
                  Update: {
                    "acknowledged_at"?: string | null,"alternative"?: boolean,"created_at"?: string,"draft"?: string | null,"format"?: Database["public"]['Enums']["file_format"],"id"?: string,"kind"?: string,"original_name"?: string,"ready_at"?: string | null,"sha256"?: string | null,"size"?: number,"state"?: Database["public"]['Enums']["file_state"],"submission"?: string | null,"uploader"?: string | null,"version"?: number
                  }
                  Relationships: [
                    {
      foreignKeyName: "submission_files_draft_fkey"
      columns: ["draft"]
isOneToOne: false
      referencedRelation: "submission_drafts"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "submission_files_kind_fkey"
      columns: ["kind"]
isOneToOne: false
      referencedRelation: "venue_file_kinds"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "submission_files_submission_fkey"
      columns: ["submission"]
isOneToOne: false
      referencedRelation: "submissions"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "submission_files_uploader_fkey"
      columns: ["uploader"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    }
                  ]
                },"submission_letters": {
                  Row: {
                    "body": string,"created_at": string,"id": string,"kind": Database["public"]['Enums']["submission_letter_kind"],"name": string | null,"submission": string,"writer": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "body": string,"created_at"?: string,"id"?: string,"kind": Database["public"]['Enums']["submission_letter_kind"],"name"?: string | null,"submission": string,"writer"?: string | null
                  }
                  Update: {
                    "body"?: string,"created_at"?: string,"id"?: string,"kind"?: Database["public"]['Enums']["submission_letter_kind"],"name"?: string | null,"submission"?: string,"writer"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "submission_letters_submission_fkey"
      columns: ["submission"]
isOneToOne: false
      referencedRelation: "submissions"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "submission_letters_writer_fkey"
      columns: ["writer"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    }
                  ]
                },"submission_people": {
                  Row: {
                    "affiliation": string,"disowned_at": string | null,"email": string | null,"id": string,"name": string,"position": number,"scholar": string | null,"submission": string
                  }
                  ComputedFields: never
                  Insert: {
                    "affiliation"?: string,"disowned_at"?: string | null,"email"?: string | null,"id"?: string,"name"?: string,"position": number,"scholar"?: string | null,"submission": string
                  }
                  Update: {
                    "affiliation"?: string,"disowned_at"?: string | null,"email"?: string | null,"id"?: string,"name"?: string,"position"?: number,"scholar"?: string | null,"submission"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "submission_people_scholar_fkey"
      columns: ["scholar"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "submission_people_submission_fkey"
      columns: ["submission"]
isOneToOne: false
      referencedRelation: "submissions"
      referencedColumns: ["id"]
    }
                  ]
                },"submission_questions": {
                  Row: {
                    "audience": Database["public"]['Enums']["submission_question_audience"],"created_at": string,"id": string,"kind": Database["public"]['Enums']["submission_question_kind"],"options": (string)[],"prompt": string,"rank": number,"required": boolean,"venueid": string
                  }
                  ComputedFields: never
                  Insert: {
                    "audience"?: Database["public"]['Enums']["submission_question_audience"],"created_at"?: string,"id"?: string,"kind": Database["public"]['Enums']["submission_question_kind"],"options"?: (string)[],"prompt": string,"rank": number,"required"?: boolean,"venueid": string
                  }
                  Update: {
                    "audience"?: Database["public"]['Enums']["submission_question_audience"],"created_at"?: string,"id"?: string,"kind"?: Database["public"]['Enums']["submission_question_kind"],"options"?: (string)[],"prompt"?: string,"rank"?: number,"required"?: boolean,"venueid"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "submission_questions_venueid_fkey"
      columns: ["venueid"]
isOneToOne: false
      referencedRelation: "venues"
      referencedColumns: ["id"]
    }
                  ]
                },"submission_types": {
                  Row: {
                    "description": string,"id": string,"name": string,"revision_of": string | null,"submission_cost": number,"venue": string
                  }
                  ComputedFields: never
                  Insert: {
                    "description"?: string,"id"?: string,"name"?: string,"revision_of"?: string | null,"submission_cost"?: number,"venue": string
                  }
                  Update: {
                    "description"?: string,"id"?: string,"name"?: string,"revision_of"?: string | null,"submission_cost"?: number,"venue"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "submission_types_revision_of_fkey"
      columns: ["revision_of"]
isOneToOne: false
      referencedRelation: "submission_types"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "submission_types_venue_fkey"
      columns: ["venue"]
isOneToOne: false
      referencedRelation: "venues"
      referencedColumns: ["id"]
    }
                  ]
                },"submissions": {
                  Row: {
                    "abstract": string | null,"authors": (string)[],"completed_at": string | null,"created_at": string,"expertise": string | null,"externalid": string,"hosted": boolean,"id": string,"imported": boolean,"new_files_allowed": boolean,"note": string | null,"offers_closed": boolean,"payments": (number)[],"previous": string | null,"previousid": string | null,"stage": Database["public"]['Enums']["submission_stage"] | null,"status": Database["public"]['Enums']["submission_status"],"submission_type": string,"submitter": string | null,"title": string,"transactions": (string)[],"venue": string
                  }
                  ComputedFields: never
                  Insert: {
                    "abstract"?: string | null,"authors": (string)[],"completed_at"?: string | null,"created_at"?: string,"expertise"?: string | null,"externalid": string,"hosted"?: boolean,"id"?: string,"imported"?: boolean,"new_files_allowed"?: boolean,"note"?: string | null,"offers_closed"?: boolean,"payments": (number)[],"previous"?: string | null,"previousid"?: string | null,"stage"?: Database["public"]['Enums']["submission_stage"] | null,"status"?: Database["public"]['Enums']["submission_status"],"submission_type": string,"submitter"?: string | null,"title"?: string,"transactions": (string)[],"venue": string
                  }
                  Update: {
                    "abstract"?: string | null,"authors"?: (string)[],"completed_at"?: string | null,"created_at"?: string,"expertise"?: string | null,"externalid"?: string,"hosted"?: boolean,"id"?: string,"imported"?: boolean,"new_files_allowed"?: boolean,"note"?: string | null,"offers_closed"?: boolean,"payments"?: (number)[],"previous"?: string | null,"previousid"?: string | null,"stage"?: Database["public"]['Enums']["submission_stage"] | null,"status"?: Database["public"]['Enums']["submission_status"],"submission_type"?: string,"submitter"?: string | null,"title"?: string,"transactions"?: (string)[],"venue"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "submissions_previous_fkey"
      columns: ["previous"]
isOneToOne: false
      referencedRelation: "submissions"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "submissions_submission_type_fkey"
      columns: ["submission_type"]
isOneToOne: false
      referencedRelation: "submission_types"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "submissions_submitter_fkey"
      columns: ["submitter"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "submissions_venue_fkey"
      columns: ["venue"]
isOneToOne: false
      referencedRelation: "venues"
      referencedColumns: ["id"]
    }
                  ]
                },"supporters": {
                  Row: {
                    "created_at": string,"id": string,"message": string,"proposalid": string,"scholarid": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"id"?: string,"message"?: string,"proposalid": string,"scholarid": string
                  }
                  Update: {
                    "created_at"?: string,"id"?: string,"message"?: string,"proposalid"?: string,"scholarid"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "supporters_proposalid_fkey"
      columns: ["proposalid"]
isOneToOne: false
      referencedRelation: "proposals"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "supporters_scholarid_fkey"
      columns: ["scholarid"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    }
                  ]
                },"thanks": {
                  Row: {
                    "approver": string | null,"author": string,"created_at": string,"decline_reason": string | null,"id": string,"message": string,"status": Database["public"]['Enums']["thanks_status"],"submission": string,"venue": string
                  }
                  ComputedFields: never
                  Insert: {
                    "approver"?: string | null,"author": string,"created_at"?: string,"decline_reason"?: string | null,"id"?: string,"message": string,"status"?: Database["public"]['Enums']["thanks_status"],"submission": string,"venue": string
                  }
                  Update: {
                    "approver"?: string | null,"author"?: string,"created_at"?: string,"decline_reason"?: string | null,"id"?: string,"message"?: string,"status"?: Database["public"]['Enums']["thanks_status"],"submission"?: string,"venue"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "thanks_approver_fkey"
      columns: ["approver"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "thanks_author_fkey"
      columns: ["author"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "thanks_submission_fkey"
      columns: ["submission"]
isOneToOne: false
      referencedRelation: "submissions"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "thanks_venue_fkey"
      columns: ["venue"]
isOneToOne: false
      referencedRelation: "venues"
      referencedColumns: ["id"]
    }
                  ]
                },"token_events": {
                  Row: {
                    "actor": string | null,"at": string,"currency": string,"op": Database["public"]['Enums']["token_op"],"prev_scholar": string | null,"prev_venue": string | null,"scholar": string | null,"seq": number,"token": string,"txn": string | null,"venue": string | null,"xid": unknown
                  }
                  ComputedFields: never
                  Insert: {
                    "actor"?: string | null,"at"?: string,"currency": string,"op": Database["public"]['Enums']["token_op"],"prev_scholar"?: string | null,"prev_venue"?: string | null,"scholar"?: string | null,"seq"?: never,"token": string,"txn"?: string | null,"venue"?: string | null,"xid"?: unknown
                  }
                  Update: {
                    "actor"?: string | null,"at"?: string,"currency"?: string,"op"?: Database["public"]['Enums']["token_op"],"prev_scholar"?: string | null,"prev_venue"?: string | null,"scholar"?: string | null,"seq"?: never,"token"?: string,"txn"?: string | null,"venue"?: string | null,"xid"?: unknown
                  }
                  Relationships: [
                    
                  ]
                },"token_return_requests": {
                  Row: {
                    "currency": string,"id": string,"requested_at": string,"requested_by": string | null,"scholar": string
                  }
                  ComputedFields: never
                  Insert: {
                    "currency": string,"id"?: string,"requested_at"?: string,"requested_by"?: string | null,"scholar": string
                  }
                  Update: {
                    "currency"?: string,"id"?: string,"requested_at"?: string,"requested_by"?: string | null,"scholar"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "token_return_requests_currency_fkey"
      columns: ["currency"]
isOneToOne: false
      referencedRelation: "currencies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "token_return_requests_requested_by_fkey"
      columns: ["requested_by"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "token_return_requests_scholar_fkey"
      columns: ["scholar"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    }
                  ]
                },"tokens": {
                  Row: {
                    "currency": string,"id": string,"scholar": string | null,"venue": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "currency": string,"id"?: string,"scholar"?: string | null,"venue"?: string | null
                  }
                  Update: {
                    "currency"?: string,"id"?: string,"scholar"?: string | null,"venue"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "tokens_currency_fkey"
      columns: ["currency"]
isOneToOne: false
      referencedRelation: "currencies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "tokens_scholar_fkey"
      columns: ["scholar"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "tokens_venue_fkey"
      columns: ["venue"]
isOneToOne: false
      referencedRelation: "venues"
      referencedColumns: ["id"]
    }
                  ]
                },"transactions": {
                  Row: {
                    "amount": number,"created_at": string,"creator": string,"currency": string,"decline_reason": string | null,"decliner": string | null,"exchange": string | null,"from_scholar": string | null,"from_venue": string | null,"id": string,"purpose": string,"seq": number,"status": Database["public"]['Enums']["transaction_status"],"submission": string | null,"to_scholar": string | null,"to_venue": string | null,"tokens": (string)[]
                  }
                  ComputedFields: never
                  Insert: {
                    "amount"?: never,"created_at"?: string,"creator": string,"currency": string,"decline_reason"?: string | null,"decliner"?: string | null,"exchange"?: string | null,"from_scholar"?: string | null,"from_venue"?: string | null,"id"?: string,"purpose": string,"seq"?: number,"status": Database["public"]['Enums']["transaction_status"],"submission"?: string | null,"to_scholar"?: string | null,"to_venue"?: string | null,"tokens": (string)[]
                  }
                  Update: {
                    "amount"?: never,"created_at"?: string,"creator"?: string,"currency"?: string,"decline_reason"?: string | null,"decliner"?: string | null,"exchange"?: string | null,"from_scholar"?: string | null,"from_venue"?: string | null,"id"?: string,"purpose"?: string,"seq"?: number,"status"?: Database["public"]['Enums']["transaction_status"],"submission"?: string | null,"to_scholar"?: string | null,"to_venue"?: string | null,"tokens"?: (string)[]
                  }
                  Relationships: [
                    {
      foreignKeyName: "transactions_creator_fkey"
      columns: ["creator"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "transactions_currency_fkey"
      columns: ["currency"]
isOneToOne: false
      referencedRelation: "currencies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "transactions_decliner_fkey"
      columns: ["decliner"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "transactions_exchange_fkey"
      columns: ["exchange"]
isOneToOne: false
      referencedRelation: "exchanges"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "transactions_from_scholar_fkey"
      columns: ["from_scholar"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "transactions_from_venue_fkey"
      columns: ["from_venue"]
isOneToOne: false
      referencedRelation: "venues"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "transactions_submission_fkey"
      columns: ["submission"]
isOneToOne: false
      referencedRelation: "submissions"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "transactions_to_scholar_fkey"
      columns: ["to_scholar"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "transactions_to_venue_fkey"
      columns: ["to_venue"]
isOneToOne: false
      referencedRelation: "venues"
      referencedColumns: ["id"]
    }
                  ]
                },"unmatched_assignments": {
                  Row: {
                    "created_at": string,"id": string,"name": string,"role": string,"submission": string,"venue": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"id"?: string,"name": string,"role": string,"submission": string,"venue": string
                  }
                  Update: {
                    "created_at"?: string,"id"?: string,"name"?: string,"role"?: string,"submission"?: string,"venue"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "unmatched_assignments_role_fkey"
      columns: ["role"]
isOneToOne: false
      referencedRelation: "roles"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "unmatched_assignments_submission_fkey"
      columns: ["submission"]
isOneToOne: false
      referencedRelation: "submissions"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "unmatched_assignments_venue_fkey"
      columns: ["venue"]
isOneToOne: false
      referencedRelation: "venues"
      referencedColumns: ["id"]
    }
                  ]
                },"venue_check_items": {
                  Row: {
                    "created_at": string,"id": string,"item": string,"rank": number,"venueid": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"id"?: string,"item": string,"rank": number,"venueid": string
                  }
                  Update: {
                    "created_at"?: string,"id"?: string,"item"?: string,"rank"?: number,"venueid"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "venue_check_items_venueid_fkey"
      columns: ["venueid"]
isOneToOne: false
      referencedRelation: "venues"
      referencedColumns: ["id"]
    }
                  ]
                },"venue_decisions": {
                  Row: {
                    "created_at": string,"due_days": number | null,"id": string,"letter": string,"name": string,"outcome": Database["public"]['Enums']["decision_outcome"],"rank": number | null,"revision_type": string | null,"venueid": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"due_days"?: number | null,"id"?: string,"letter"?: string,"name": string,"outcome": Database["public"]['Enums']["decision_outcome"],"rank"?: number | null,"revision_type"?: string | null,"venueid": string
                  }
                  Update: {
                    "created_at"?: string,"due_days"?: number | null,"id"?: string,"letter"?: string,"name"?: string,"outcome"?: Database["public"]['Enums']["decision_outcome"],"rank"?: number | null,"revision_type"?: string | null,"venueid"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "venue_decisions_revision_type_fkey"
      columns: ["revision_type","venueid"]
isOneToOne: false
      referencedRelation: "submission_types"
      referencedColumns: ["id","venue"]
    },{
      foreignKeyName: "venue_decisions_venueid_fkey"
      columns: ["venueid"]
isOneToOne: false
      referencedRelation: "venues"
      referencedColumns: ["id"]
    }
                  ]
                },"venue_email_templates": {
                  Row: {
                    "body": string,"id": string,"subject": string,"template": string,"venueid": string
                  }
                  ComputedFields: never
                  Insert: {
                    "body": string,"id"?: string,"subject": string,"template": string,"venueid": string
                  }
                  Update: {
                    "body"?: string,"id"?: string,"subject"?: string,"template"?: string,"venueid"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "venue_email_templates_venueid_fkey"
      columns: ["venueid"]
isOneToOne: false
      referencedRelation: "venues"
      referencedColumns: ["id"]
    }
                  ]
                },"venue_file_kinds": {
                  Row: {
                    "audience": Database["public"]['Enums']["submission_question_audience"],"created_at": string,"formats": (Database["public"]['Enums']["file_format"])[],"guidance": string,"id": string,"max_mb": number,"name": string,"rank": number,"required": boolean,"retired": boolean,"venueid": string
                  }
                  ComputedFields: never
                  Insert: {
                    "audience"?: Database["public"]['Enums']["submission_question_audience"],"created_at"?: string,"formats": (Database["public"]['Enums']["file_format"])[],"guidance"?: string,"id"?: string,"max_mb"?: number,"name": string,"rank": number,"required"?: boolean,"retired"?: boolean,"venueid": string
                  }
                  Update: {
                    "audience"?: Database["public"]['Enums']["submission_question_audience"],"created_at"?: string,"formats"?: (Database["public"]['Enums']["file_format"])[],"guidance"?: string,"id"?: string,"max_mb"?: number,"name"?: string,"rank"?: number,"required"?: boolean,"retired"?: boolean,"venueid"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "venue_file_kinds_venueid_fkey"
      columns: ["venueid"]
isOneToOne: false
      referencedRelation: "venues"
      referencedColumns: ["id"]
    }
                  ]
                },"venue_manuscript_numbers": {
                  Row: {
                    "next": number,"venue": string
                  }
                  ComputedFields: never
                  Insert: {
                    "next"?: number,"venue": string
                  }
                  Update: {
                    "next"?: number,"venue"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "venue_manuscript_numbers_venue_fkey"
      columns: ["venue"]
isOneToOne: true
      referencedRelation: "venues"
      referencedColumns: ["id"]
    }
                  ]
                },"venues": {
                  Row: {
                    "admins": (string)[],"anonymous_assignments": boolean,"currency": string,"default_editor": string | null,"description": string,"desk_reject_refund": Database["public"]['Enums']["desk_reject_refund"],"discuss_after_decision": boolean,"discussion_opens": Database["public"]['Enums']["discussion_opening"],"hosting_enabled": boolean,"hosts_reviews": boolean,"id": string,"inactive": string | null,"manuscript_id_pattern": string | null,"offer_expertise_prompt": string | null,"payment_free": boolean,"pdf_reports": Database["public"]['Enums']["pdf_report_setting"],"relevant_venues": (string)[],"reply_days": number,"reply_emails": (string)[],"review_system_url": string | null,"review_waits_for_payment": boolean,"reviewer_label_set": Database["public"]['Enums']["reviewer_label_set"],"reviewers_named": boolean,"reviewers_see": Database["public"]['Enums']["decision_sharing"],"reviewing_policies": string,"reviews_separate": boolean,"role_expertise_prompt": string | null,"short_title": string,"slug": string | null,"title": string,"transaction_reminder_frequency_days": number,"transaction_reminder_time": string | null,"url": string,"vet_thanks": boolean,"welcome_amount": number
                  }
                  ComputedFields: never
                  Insert: {
                    "admins"?: (string)[],"anonymous_assignments"?: boolean,"currency": string,"default_editor"?: string | null,"description"?: string,"desk_reject_refund"?: Database["public"]['Enums']["desk_reject_refund"],"discuss_after_decision"?: boolean,"discussion_opens"?: Database["public"]['Enums']["discussion_opening"],"hosting_enabled"?: boolean,"hosts_reviews"?: boolean,"id"?: string,"inactive"?: string | null,"manuscript_id_pattern"?: string | null,"offer_expertise_prompt"?: string | null,"payment_free"?: boolean,"pdf_reports"?: Database["public"]['Enums']["pdf_report_setting"],"relevant_venues"?: (string)[],"reply_days"?: number,"reply_emails"?: (string)[],"review_system_url"?: string | null,"review_waits_for_payment"?: boolean,"reviewer_label_set"?: Database["public"]['Enums']["reviewer_label_set"],"reviewers_named"?: boolean,"reviewers_see"?: Database["public"]['Enums']["decision_sharing"],"reviewing_policies"?: string,"reviews_separate"?: boolean,"role_expertise_prompt"?: string | null,"short_title"?: string,"slug"?: string | null,"title"?: string,"transaction_reminder_frequency_days"?: number,"transaction_reminder_time"?: string | null,"url"?: string,"vet_thanks"?: boolean,"welcome_amount": number
                  }
                  Update: {
                    "admins"?: (string)[],"anonymous_assignments"?: boolean,"currency"?: string,"default_editor"?: string | null,"description"?: string,"desk_reject_refund"?: Database["public"]['Enums']["desk_reject_refund"],"discuss_after_decision"?: boolean,"discussion_opens"?: Database["public"]['Enums']["discussion_opening"],"hosting_enabled"?: boolean,"hosts_reviews"?: boolean,"id"?: string,"inactive"?: string | null,"manuscript_id_pattern"?: string | null,"offer_expertise_prompt"?: string | null,"payment_free"?: boolean,"pdf_reports"?: Database["public"]['Enums']["pdf_report_setting"],"relevant_venues"?: (string)[],"reply_days"?: number,"reply_emails"?: (string)[],"review_system_url"?: string | null,"review_waits_for_payment"?: boolean,"reviewer_label_set"?: Database["public"]['Enums']["reviewer_label_set"],"reviewers_named"?: boolean,"reviewers_see"?: Database["public"]['Enums']["decision_sharing"],"reviewing_policies"?: string,"reviews_separate"?: boolean,"role_expertise_prompt"?: string | null,"short_title"?: string,"slug"?: string | null,"title"?: string,"transaction_reminder_frequency_days"?: number,"transaction_reminder_time"?: string | null,"url"?: string,"vet_thanks"?: boolean,"welcome_amount"?: number
                  }
                  Relationships: [
                    {
      foreignKeyName: "venues_currency_fkey"
      columns: ["currency"]
isOneToOne: false
      referencedRelation: "currencies"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "venues_default_editor_fkey"
      columns: ["default_editor"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    }
                  ]
                },"volunteer_digests": {
                  Row: {
                    "checked_at": string | null,"fingerprint": string | null,"scholar": string,"sent_at": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "checked_at"?: string | null,"fingerprint"?: string | null,"scholar": string,"sent_at"?: string | null
                  }
                  Update: {
                    "checked_at"?: string | null,"fingerprint"?: string | null,"scholar"?: string,"sent_at"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "volunteer_digests_scholar_fkey"
      columns: ["scholar"]
isOneToOne: true
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    }
                  ]
                },"volunteers": {
                  Row: {
                    "accepted": Database["public"]['Enums']["invited"],"active": boolean,"created_at": string,"expertise": string,"id": string,"papers": number | null,"roleid": string,"scholarid": string
                  }
                  ComputedFields: never
                  Insert: {
                    "accepted"?: Database["public"]['Enums']["invited"],"active"?: boolean,"created_at"?: string,"expertise": string,"id"?: string,"papers"?: number | null,"roleid": string,"scholarid": string
                  }
                  Update: {
                    "accepted"?: Database["public"]['Enums']["invited"],"active"?: boolean,"created_at"?: string,"expertise"?: string,"id"?: string,"papers"?: number | null,"roleid"?: string,"scholarid"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "volunteers_roleid_fkey"
      columns: ["roleid"]
isOneToOne: false
      referencedRelation: "roles"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "volunteers_scholarid_fkey"
      columns: ["scholarid"]
isOneToOne: false
      referencedRelation: "scholars"
      referencedColumns: ["id"]
    }
                  ]
                }
          }
          Views: {
            [_ in never]: never
          }
          Functions: {
            "_accept_waiting":
{ Args: { "_assignment": string }; Returns: undefined
                           },
"_add_file":
{ Args: { "_alternative": boolean,"_draft": string,"_kind": string,"_name": string,"_size": number,"_submission": string,"_venue": string }; Returns: string
                           },
"_answers_authors":
{ Args: { "_scholar": string,"_submission": string }; Returns: boolean
                           },
"_apply_authors":
{ Args: { "_people": Json,"_proposer": string,"_submission": string }; Returns: undefined
                           },
"_assigned_since":
{ Args: { "_submission": string }; Returns: string
                           },
"_assignment_pay":
{ Args: { "_assignment": string }; Returns: number
                           },
"_assignment_pay_excluding":
{ Args: { "_assignment": string,"_excluded": (string)[] }; Returns: number
                           },
"_author_list":
{ Args: { "_submission": string }; Returns: Json
                           },
"_authorize_bulk_submissions":
{ Args: { "_venue": string }; Returns: string
                           },
"_awaiting_check":
{ Args: { "_submission": string }; Returns: boolean
                           },
"_awaiting_payment":
{ Args: { "_submission": string }; Returns: boolean
                           },
"_awaits_answer":
{ Args: { "_assignment": string }; Returns: boolean
                           },
"_backfill_shortfall_mints":
{ Args: Record<PropertyKey, never>; Returns: number
                           },
"_can_open_file":
{ Args: { "_file": Omit<Database["public"]['Tables']["submission_files"]['Row'], Database["public"]['Tables']["submission_files"]['ComputedFields']> }; Returns: boolean
                           },
"_cancel_invitations":
{ Args: { "_invitations": (string)[] }; Returns: undefined
                           },
"_charge_authors":
{ Args: { "_authors": (string)[],"_caller": string,"_currency": string,"_payments": (number)[],"_purpose": string,"_venue": string }; Returns: (string)[]
                           },
"_check_complete":
{ Args: { "_answers": Json,"_draft": string,"_submission": string,"_venue": string }; Returns: undefined
                           },
"_check_inviting":
{ Args: { "_due_at": string,"_role": string,"_submission": string }; Returns: undefined
                           },
"_checked_authors":
{ Args: { "_people": Json,"_submission": string }; Returns: Json
                           },
"_checked_message":
{ Args: { "_message": Json }; Returns: Json
                           },
"_choose_editor":
{ Args: { "_authors": (string)[],"_submission": string,"_venue": string }; Returns: {
              "role": string,"scholar": string
            }[]
                           },
"_conversation_open":
{ Args: { "_conversation": string }; Returns: boolean
                           },
"_decide_review":
{ Args: { "_message": string,"_outcome": Database["public"]['Enums']["review_outcome"],"_paid": boolean,"_review": string }; Returns: number
                           },
"_decided":
{ Args: { "_submission": string }; Returns: boolean
                           },
"_decision_part":
{ Args: { "_submission": string }; Returns: Database["public"]['Enums']["decision_part"]
                           },
"_decision_to_send":
{ Args: { "_revision": number,"_submission": string }; Returns: Record<string, unknown>
                           },
"_discussant":
{ Args: { "_scholar": string,"_submission": string }; Returns: {
              "assignment": string | null,
"created_at": string,
"draft": NonNullable<Json>,
"form": NonNullable<Json>,
"id": string,
"label": string | null,
"named": boolean,
"named_to_authors": boolean,
"revision": number,
"role": string | null,
"role_name": string,
"scholar": string | null,
"separate": boolean,
"submission": string,
"updated_at": string
            }[]
                          SetofOptions: {
        from: "*"
        to: "reviews"
        isOneToOne: false
        isSetofReturn: true
      } },
"_discussion_state":
{ Args: { "_submission": string }; Returns: Database["public"]['Enums']["discussion_readiness"]
                           },
"_distinct_options":
{ Args: { "_options": (string)[] }; Returns: boolean
                           },
"_editors_pay":
{ Args: { "_submission": string }; Returns: number
                           },
"_edits_submission":
{ Args: { "_submission": string }; Returns: boolean
                           },
"_emailed_invitation":
{ Args: { "_token": string }; Returns: string
                           },
"_enroll_volunteer":
{ Args: { "_caller": string,"_volunteer": string }; Returns: undefined
                           },
"_exchange_minters":
{ Args: { "_exchange": string }; Returns: string[]
                           },
"_file_name":
{ Args: { "_file": Omit<Database["public"]['Tables']["submission_files"]['Row'], Database["public"]['Tables']["submission_files"]['ComputedFields']> }; Returns: string
                           },
"_files_status":
{ Args: { "_submission": string }; Returns: Database["public"]['Enums']["paper_files_status"]
                           },
"_finish_merger":
{ Args: { "_exchange": string }; Returns: undefined
                           },
"_finish_submission":
{ Args: { "_closer": string,"_mint_purpose_template": string,"_payment_purpose_template": string,"_submission_id": string }; Returns: Json
                           },
"_hand_off_editor":
{ Args: { "_scholar": string,"_submission_id": string }; Returns: string
                           },
"_handles_paper":
{ Args: { "_role": string,"_scholar": string,"_submission": string }; Returns: boolean
                           },
"_has_pdf":
{ Args: { "_draft": string,"_kind": string,"_submission": string }; Returns: boolean
                           },
"_in_conversation":
{ Args: { "_conversation": string,"_scholar": string }; Returns: boolean
                           },
"_invitation_says":
{ Args: { "_invitation": string }; Returns: Json
                           },
"_invite_author":
{ Args: { "_person": string }; Returns: undefined
                           },
"_invited_person":
{ Args: { "_token": string }; Returns: {
              "person": string,"state": string
            }[]
                           },
"_invites_reviewers":
{ Args: { "_submission": string }; Returns: boolean
                           },
"_is_answer":
{ Args: { "_answer": string,"_question": Omit<Database["public"]['Tables']["submission_questions"]['Row'], Database["public"]['Tables']["submission_questions"]['ComputedFields']> }; Returns: boolean
                           },
"_is_recused":
{ Args: { "_scholar": string,"_submission": string }; Returns: boolean
                           },
"_kept_shares":
{ Args: { "_keep": number,"_submission": string }; Returns: {
              "kept": number,"paid": number,"scholar": string,"transaction": string
            }[]
                           },
"_label_reviewer":
{ Args: { "_scholar": string,"_submission": string }; Returns: string
                           },
"_leaves_on_decision":
{ Args: { "_submission": string }; Returns: {
              "approved": boolean,
"approved_at": string | null,
"compensation_requested_at": string | null,
"completed": boolean,
"confirmed_at": string | null,
"created_at": string,
"decline_reason": string | null,
"decline_reason_id": string | null,
"declined_at": string | null,
"declined_by": string | null,
"due_at": string | null,
"id": string,
"offer": boolean,
"preferenceid": string | null,
"role": string,
"scholar": string,
"submission": string,
"venue": string
            }[]
                          SetofOptions: {
        from: "*"
        to: "assignments"
        isOneToOne: false
        isSetofReturn: true
      } },
"_live_amount":
{ Args: { "_amount": number,"_currency": string }; Returns: number
                           },
"_live_currency":
{ Args: { "_currency": string }; Returns: string
                           },
"_may_review":
{ Args: { "_assignment": string }; Returns: boolean
                           },
"_may_write_decision":
{ Args: { "_submission": string }; Returns: boolean
                           },
"_merge_step":
{ Args: { "_budget": number,"_exchange": string }; Returns: boolean
                           },
"_message_for":
{ Args: { "_event": string }; Returns: Json
                           },
"_move_tokens":
{ Args: { "_amount": number,"_currency": string,"_from_scholar": string,"_from_venue": string,"_mint_creator"?: string,"_mint_purpose"?: string,"_mint_shortfall"?: boolean,"_shortfall_message"?: string,"_to_scholar": string,"_to_venue": string }; Returns: (string)[]
                           },
"_next_manuscript_id":
{ Args: { "_previous": string,"_venue": string }; Returns: string
                           },
"_notice_venue":
{ Args: { "_about": string,"_event": string,"_scholars": (string)[],"_sent": boolean }; Returns: string
                           },
"_notify_exchange":
{ Args: { "_actor": string,"_detail": string,"_event": string,"_exchange": string }; Returns: undefined
                           },
"_notify_new_volunteer":
{ Args: { "_roleid": string,"_scholarid": string,"_venueid": string }; Returns: number
                           },
"_notify_unmatched_name_joined":
{ Args: { "_scholar": string }; Returns: number
                           },
"_offer_limit":
{ Args: { "_role": string,"_scholar": string }; Returns: {
              "offer_limit": number,"used": number
            }[]
                           },
"_open_discussion":
{ Args: { "_submission": string }; Returns: undefined
                           },
"_open_paper":
{ Args: { "_submission": string }; Returns: undefined
                           },
"_owes_review":
{ Args: { "_assignment": string }; Returns: boolean
                           },
"_paper_at_stage":
{ Args: { "_stages": (Database["public"]['Enums']["submission_stage"])[],"_submission": string }; Returns: undefined
                           },
"_pay_for_review":
{ Args: { "_assignment": string,"_decision": number,"_mint_purpose_template": string,"_payment_purpose_template": string }; Returns: Json
                           },
"_propose_exchange":
{ Args: { "_amount_from": number,"_amount_to": number,"_from": string,"_kind": Database["public"]['Enums']["exchange_kind"],"_note": string,"_to": string }; Returns: Json
                           },
"_reads_reviews":
{ Args: { "_submission": string }; Returns: boolean
                           },
"_record_answer":
{ Args: { "_invitation": string,"_note": string,"_scholar": string,"_status": Database["public"]['Enums']["review_invitation_status"] }; Returns: undefined
                           },
"_refund_authors":
{ Args: { "_by": string,"_keep": number,"_pay": boolean,"_purpose": string,"_reason": string,"_submission": string }; Returns: Json
                           },
"_remind_at":
{ Args: { "_created_at": string,"_reply_by": string }; Returns: string
                           },
"_reply_by":
{ Args: { "_submission": string }; Returns: string
                           },
"_require_live_currency":
{ Args: { "_currency": string }; Returns: undefined
                           },
"_rescale":
{ Args: { "_amount": number,"_from": number,"_to": number }; Returns: number
                           },
"_review_decision":
{ Args: { "_review": string }; Returns: {
              "created_at": string,
"decider": string | null,
"id": number,
"message": string,
"outcome": Database["public"]['Enums']["review_outcome"],
"paid": boolean,
"review": string,
"version": string
            }[]
                          SetofOptions: {
        from: "*"
        to: "review_decisions"
        isOneToOne: false
        isSetofReturn: true
      } },
"_review_form":
{ Args: { "_role": string,"_submission": string }; Returns: Json
                           },
"_review_outstanding":
{ Args: { "_assignment": string }; Returns: boolean
                           },
"_review_remind_at":
{ Args: { "_due_at": string,"_kind": Database["public"]['Enums']["review_reminder_kind"],"_since": string }; Returns: string
                           },
"_review_to_answer":
{ Args: { "_review": string,"_version": number }; Returns: {
              "assignment": string | null,
"created_at": string,
"draft": NonNullable<Json>,
"form": NonNullable<Json>,
"id": string,
"label": string | null,
"named": boolean,
"named_to_authors": boolean,
"revision": number,
"role": string | null,
"role_name": string,
"scholar": string | null,
"separate": boolean,
"submission": string,
"updated_at": string
            }
                          SetofOptions: {
        from: "*"
        to: "reviews"
        isOneToOne: true
        isSetofReturn: false
      } },
"_reviewed_paper":
{ Args: { "_submission": string }; Returns: {
              "scholar": string,"withheld": boolean
            }[]
                           },
"_reviewer_in":
{ Args: { "_conversation": string,"_scholar": string }; Returns: boolean
                           },
"_reviewing_seat":
{ Args: { "_assignment": string }; Returns: boolean
                           },
"_reviews_for_authors":
{ Args: { "_versions": (string)[] }; Returns: Json
                           },
"_save_answers":
{ Args: { "_answers": Json,"_submission": string }; Returns: undefined
                           },
"_seat_editor":
{ Args: { "_submission": string }; Returns: string
                           },
"_settle_decided":
{ Args: { "_mint_purpose_template": string,"_payment_purpose_template": string,"_seats": (string)[],"_submission": string }; Returns: Json
                           },
"_settle_exchange":
{ Args: { "_actor": string,"_exchange": string }; Returns: boolean
                           },
"_settled_by_decision":
{ Args: { "_submission": string }; Returns: {
              "assignment": string,"work": string
            }[]
                           },
"_shared_after_decision":
{ Args: { "_submission": string }; Returns: Database["public"]['Enums']["decision_sharing"]
                           },
"_side_in":
{ Args: { "_conversation": string,"_scholar": string }; Returns: Database["public"]['Enums']["paper_message_side"]
                           },
"_start_decisions":
{ Args: { "_venue": string }; Returns: undefined
                           },
"_stop_handling":
{ Args: { "_scholar": string,"_submission": string }; Returns: undefined
                           },
"_takes_file":
{ Args: { "_alternative": boolean,"_format": Database["public"]['Enums']["file_format"],"_kind": Omit<Database["public"]['Tables']["venue_file_kinds"]['Row'], Database["public"]['Tables']["venue_file_kinds"]['ComputedFields']>,"_size": number }; Returns: boolean
                           },
"_takes_new_file":
{ Args: { "_alternative": boolean,"_kind": string,"_submission": string }; Returns: boolean
                           },
"_tell_about_review":
{ Args: { "_event": string,"_review": string }; Returns: undefined
                           },
"_tell_authors":
{ Args: { "_event": string,"_except": string,"_name": string,"_submission": string }; Returns: undefined
                           },
"_tell_closed":
{ Args: { "_closer": string,"_messages": Json,"_payouts": Json,"_removed": Json,"_submission": string }; Returns: Json
                           },
"_tell_due_date":
{ Args: { "_assignment": string,"_event": string }; Returns: undefined
                           },
"_tell_editors_of_decision":
{ Args: { "_event": string,"_submission": string }; Returns: undefined
                           },
"_tell_handlers":
{ Args: { "_event": string,"_submission": string }; Returns: undefined
                           },
"_tell_inviter":
{ Args: { "_event": string,"_inviter": string,"_role": string,"_submission": string }; Returns: undefined
                           },
"_told_about":
{ Args: { "_conversation": string }; Returns: {
              "scholar": string
            }[]
                           },
"_undecided":
{ Args: { "_submission": string }; Returns: boolean
                           },
"_unread_messages":
{ Args: { "_conversation": string,"_scholar": string }; Returns: number
                           },
"_use_messages":
{ Args: { "_allowed": (string)[],"_messages": Json,"_writer": string }; Returns: undefined
                           },
"_venue_cover":
{ Args: { "_venue": string }; Returns: {
              "scholar": string
            }[]
                           },
"_versions_to_release":
{ Args: { "_submission": string }; Returns: (string)[]
                           },
"_welcome_volunteer":
{ Args: { "_reason": string,"_roleid": string,"_scholar": string,"_welcomer": string }; Returns: number
                           },
"_without_contact":
{ Args: { "_email": string,"_people": Json,"_scholar": string }; Returns: Json
                           },
"_write_in":
{ Args: { "_conversation": string }; Returns: {
              "created_at": string,
"id": string,
"kind": Database["public"]['Enums']["paper_conversation_kind"],
"label": string | null,
"reviewer": string | null,
"role": string | null,
"role_name": string | null,
"submission": string
            }
                          SetofOptions: {
        from: "*"
        to: "paper_conversations"
        isOneToOne: true
        isSetofReturn: false
      } },
"_write_to_invitee":
{ Args: { "_event": string,"_invitation": string }; Returns: boolean
                           },
"accept_authorship":
{ Args: { "_token": string }; Returns: Json
                           },
"accept_offer":
{ Args: { "_assignment": string,"_messages"?: Json }; Returns: undefined
                           },
"accept_review":
{ Args: { "_mint_purpose_template": string,"_payment_purpose_template": string,"_review": string,"_version": number }; Returns: Json
                           },
"accept_role_invite":
{ Args: { "_expertise"?: string,"_papers"?: number,"_response": Database["public"]['Enums']["invited"],"_volunteer_id": string }; Returns: Json
                           },
"accessibility_request":
{ Args: { "_submission": string }; Returns: {
              "asked_on": string,"kind": string,"state": Database["public"]['Enums']["accessibility_request_state"]
            }[]
                           },
"acknowledge_report":
{ Args: { "_file": string,"_read": boolean }; Returns: undefined
                           },
"add_to_role":
{ Args: { "_messages"?: Json,"_role": string,"_scholars": (string)[] }; Returns: (string)[]
                           },
"add_to_role_and_match":
{ Args: { "_messages"?: Json,"_name": string,"_role": string,"_scholar": string,"_venue": string }; Returns: Json
                           },
"allow_new_files":
{ Args: { "_allow": boolean,"_messages"?: Json,"_submission": string }; Returns: undefined
                           },
"answer_emailed_invitation":
{ Args: { "_answer": Database["public"]['Enums']["review_invitation_status"],"_note": string,"_token": string }; Returns: Json
                           },
"answer_invitation":
{ Args: { "_answer": Database["public"]['Enums']["review_invitation_status"],"_invitation": string,"_note": string }; Returns: Database["public"]['Enums']["review_invitation_status"]
                           },
"approve_exchange":
{ Args: { "_exchange": string }; Returns: boolean
                           },
"approve_thanks":
{ Args: { "_id": string }; Returns: Json
                           },
"approve_transaction":
{ Args: { "_transaction_id": string }; Returns: Json
                           },
"approve_venue_proposal":
{ Args: { "_proposal_id": string }; Returns: Json
                           },
"assign_submissions":
{ Args: { "_dry_run": boolean,"_role": string,"_rows": Json,"_venue": string }; Returns: Json
                           },
"assignment_loads":
{ Args: { "_scholars": (string)[],"_venue": string }; Returns: {
              "count": number,"invited": number,"role": string,"scholar": string
            }[]
                           },
"author_changes_for":
{ Args: { "_submission": string }; Returns: {
              "created_at": string,"decided_at": string,"id": string,"people": Json,"previous": Json,"proposer": string,"reason": string,"response": string,"status": Database["public"]['Enums']["author_change_status"]
            }[]
                           },
"authorship_invitation":
{ Args: { "_token": string }; Returns: Json
                           },
"awaits_payment":
{ Args: { "_submission": string }; Returns: boolean
                           },
"backfill_orcid_profiles":
{ Args: { "_limit"?: number }; Returns: number
                           },
"bulk_emails":
{ Args: { "_action": string,"_submissions": (string)[],"_venue": string }; Returns: {
              "args": Json,"count": number,"event": string
            }[]
                           },
"bulk_import_submissions":
{ Args: { "_import_note": string,"_submissions": Json,"_venueid": string }; Returns: Json
                           },
"call_for_volunteers_status":
{ Args: { "_role": string }; Returns: Json
                           },
"can_approve_assignment":
{ Args: { "_role": string,"_submission": string }; Returns: boolean
                           },
"can_claim_editor_role":
{ Args: { "_role": string,"_submission": string }; Returns: boolean
                           },
"can_read_answer":
{ Args: { "_audience": Database["public"]['Enums']["submission_question_audience"],"_submission": string }; Returns: boolean
                           },
"can_scout_volunteers":
{ Args: { "_venue": string }; Returns: boolean
                           },
"can_see_balances":
{ Args: { "_currency": string }; Returns: boolean
                           },
"can_see_conflicts":
{ Args: { "_submission": string }; Returns: boolean
                           },
"can_see_submission_authors":
{ Args: { "_submission": string }; Returns: boolean
                           },
"can_see_volunteer":
{ Args: { "_volunteer": string }; Returns: boolean
                           },
"can_staff_role":
{ Args: { "_role": string }; Returns: boolean
                           },
"cancel_author_change":
{ Args: { "_request": string }; Returns: undefined
                           },
"cancel_invitation":
{ Args: { "_invitation": string,"_messages"?: Json }; Returns: undefined
                           },
"check_file_upload":
{ Args: { "_file": string }; Returns: {
              "format": Database["public"]['Enums']["file_format"],"size": number
            }[]
                           },
"close_accessibility_request":
{ Args: { "_submission": string }; Returns: undefined
                           },
"close_submission":
{ Args: { "_messages"?: Json,"_mint_purpose_template": string,"_pay": (string)[],"_payment_purpose_template": string,"_remove": (string)[],"_submission_id": string }; Returns: Json
                           },
"close_submissions":
{ Args: { "_messages"?: Json,"_mint_purpose_template": string,"_pay_editors": boolean,"_payment_purpose_template": string,"_submissions": (string)[],"_venue": string }; Returns: Json
                           },
"complete_assignment":
{ Args: { "_assignment_id": string,"_mint_purpose_template": string,"_payment_purpose_template": string }; Returns: Json
                           },
"completed_counts":
{ Args: { "_scholars": (string)[],"_venue": string }; Returns: {
              "count": number,"scholar": string
            }[]
                           },
"confirm_assignment":
{ Args: { "_conflicted": boolean,"_submission": string }; Returns: undefined
                           },
"conservation_violations":
{ Args: { "_currency"?: string }; Returns: {
              "actual": number,"currency": string,"expected": number,"holder": string,"kind": string
            }[]
                           },
"continue_mergers":
{ Args: Record<PropertyKey, never>; Returns: number
                           },
"conversation_messages":
{ Args: { "_conversation": string }; Returns: {
              "body": string,"created_at": string,"editable": boolean,"edited_at": string,"hidden": boolean,"id": string,"label_item": number,"label_set": Database["public"]['Enums']["reviewer_label_set"],"mine": boolean,"role_name": string,"side": Database["public"]['Enums']["paper_message_side"],"withdrawn": boolean,"writer": string
            }[]
                           },
"conversation_revisions":
{ Args: { "_conversation": string }; Returns: {
              "label_item": number,"label_set": Database["public"]['Enums']["reviewer_label_set"],"mine": boolean,"review": string,"role_name": string,"submitted_at": string,"version": number,"writer": string
            }[]
                           },
"convert_tokens":
{ Args: { "_bundles": number,"_exchange": string }; Returns: Json
                           },
"correct_decision":
{ Args: { "_messages"?: Json,"_previous": number,"_revision": number,"_submission": string }; Returns: undefined
                           },
"create_role":
{ Args: { "_description"?: string,"_name": string,"_venue": string }; Returns: {
              "anonymous_authors": boolean,
"approver": string | null,
"decision_part": Database["public"]['Enums']["decision_part"],
"description": string,
"desired_assignments": number,
"due_days": number,
"id": string,
"invited": boolean,
"max_offers": number | null,
"name": string,
"people_needed": number,
"priority": number,
"shares_compensation": boolean,
"takes_offers": boolean,
"venueid": string,
"volunteer_visibility": Database["public"]['Enums']["volunteer_visibility"]
            }
                          SetofOptions: {
        from: "*"
        to: "roles"
        isOneToOne: true
        isSetofReturn: false
      } },
"create_submission":
{ Args: { "_authors": (string)[],"_expertise": string,"_external_id": string,"_note": string,"_payments": (number)[],"_previous": string,"_previous_id": string,"_purpose": string,"_submission_type": string,"_title": string,"_venue": string }; Returns: Json
                           },
"create_submission_draft":
{ Args: { "_venue": string }; Returns: string
                           },
"create_volunteer":
{ Args: { "_accepted": boolean,"_compensate": boolean,"_expertise"?: string,"_papers": number,"_roleid": string,"_scholarid": string }; Returns: Json
                           },
"currency_digest_candidates":
{ Args: Record<PropertyKey, never>; Returns: {
              "currency": string,"flows": Json,"health": Json,"name": string,"reserves": Json,"scholar": string,"target_max": number,"target_min": number
            }[]
                           },
"currency_flows":
{ Args: { "_currency": string,"_months"?: number }; Returns: {
              "charged": number,"circulating_end": number,"converted_in": number,"converted_out": number,"gifted": number,"minted": number,"month": string,"paid_out": number,"welcomed": number
            }[]
                           },
"currency_health":
{ Args: { "_currency": string }; Returns: Json
                           },
"currency_holder_counts":
{ Args: { "_currency": string }; Returns: Json
                           },
"currency_largest_holders":
{ Args: { "_currency": string,"_limit"?: number }; Returns: {
              "active": boolean,"balance": number,"erased": boolean,"last_activity": string,"name": string,"requested_at": string,"scholar": string
            }[]
                           },
"currency_reciprocity":
{ Args: { "_currency": string }; Returns: Json
                           },
"currency_reserves":
{ Args: { "_currency": string }; Returns: {
              "charged_90d": number,"owed": number,"paid_out_90d": number,"path": string,"pending_mint_tokens": number,"pending_mints": number,"reserve": number,"title": string,"venue": string
            }[]
                           },
"decide_author_change":
{ Args: { "_approve": boolean,"_messages"?: Json,"_request": string,"_response": string }; Returns: undefined
                           },
"decision_preview":
{ Args: { "_submission": string }; Returns: {
              "editor_pay": number,"improving": number,"reviewers": number,"reviews": Json,"versions": (string)[],"warnings": Json,"work": Json
            }[]
                           },
"decline_authorship":
{ Args: { "_token": string }; Returns: Json
                           },
"decline_exchange":
{ Args: { "_exchange": string,"_reason": string }; Returns: undefined
                           },
"decline_extension":
{ Args: { "_messages"?: Json,"_request": string }; Returns: undefined
                           },
"decline_offer":
{ Args: { "_assignment": string,"_reason": string,"_reason_id"?: string }; Returns: Json
                           },
"decline_thanks":
{ Args: { "_id": string,"_reason": string }; Returns: Json
                           },
"decline_venue_proposal":
{ Args: { "_proposal_id": string }; Returns: number
                           },
"delete_role":
{ Args: { "_messages"?: Json,"_role": string }; Returns: Json
                           },
"delete_submissions":
{ Args: { "_submissions": (string)[],"_venue": string }; Returns: Json
                           },
"disclaim_authorship":
{ Args: { "_submission": string }; Returns: undefined
                           },
"discussion_state":
{ Args: { "_submission": string }; Returns: Database["public"]['Enums']["discussion_readiness"]
                           },
"draft_files":
{ Args: { "_draft": string }; Returns: {
              "acknowledged": boolean,"alternative": boolean,"format": Database["public"]['Enums']["file_format"],"id": string,"kind": string,"original_name": string,"ready_at": string,"size": number
            }[]
                           },
"edit_message":
{ Args: { "_body": string,"_message": string }; Returns: undefined
                           },
"email_reaches":
{ Args: { "_about": string,"_event": string,"_scholars"?: (string)[] }; Returns: boolean
                           },
"emailed_invitation":
{ Args: { "_token": string }; Returns: Json
                           },
"end_exchange":
{ Args: { "_exchange": string,"_reason": string }; Returns: undefined
                           },
"ensure_scholar":
{ Args: Record<PropertyKey, never>; Returns: string
                           },
"erase_scholar":
{ Args: { "_note"?: string,"_scholar"?: string }; Returns: Json
                           },
"exchange_volumes":
{ Args: { "_currency": string }; Returns: {
              "converted_90d": number,"exchange": string
            }[]
                           },
"export_scholar_data":
{ Args: { "_scholar"?: string }; Returns: Json
                           },
"file_download_log":
{ Args: { "_manuscript": string,"_venue": string }; Returns: {
              "at": string,"file": string,"id": string,"scholar": string
            }[]
                           },
"files_removed":
{ Args: { "_files": (string)[] }; Returns: undefined
                           },
"files_status":
{ Args: { "_submission": string }; Returns: Database["public"]['Enums']["paper_files_status"]
                           },
"finish_file_upload":
{ Args: { "_file": string,"_sha256": string }; Returns: undefined
                           },
"forget_scholar":
{ Args: { "_scholar": string }; Returns: Json
                           },
"hide_message":
{ Args: { "_hide": boolean,"_message": string }; Returns: undefined
                           },
"invite_again":
{ Args: { "_invitation": string,"_messages"?: Json }; Returns: undefined
                           },
"invite_author":
{ Args: { "_person": string }; Returns: undefined
                           },
"invite_by_email":
{ Args: { "_due_at": string,"_email": string,"_messages"?: Json,"_name": string,"_role": string,"_submission": string }; Returns: string
                           },
"invite_to_review":
{ Args: { "_due_at": string,"_messages"?: Json,"_role": string,"_scholar": string,"_submission": string }; Returns: string
                           },
"is_recused":
{ Args: { "_submission": string }; Returns: boolean
                           },
"isadmin":
{ Args: { "_venueid": string }; Returns: boolean
                           },
"isassigned":
{ Args: { "_submissionid": string }; Returns: boolean
                           },
"isauthor":
{ Args: { "_submissionid": string }; Returns: boolean
                           },
"isconflicted":
{ Args: { "_submissionid": string }; Returns: boolean
                           },
"isminter":
{ Args: { "_currencyid": string,"_scholarid": string }; Returns: boolean
                           },
"ispriorityzero":
{ Args: { "_venueid": string }; Returns: boolean
                           },
"issteward":
{ Args: Record<PropertyKey, never>; Returns: boolean
                           },
"isvenueinactive":
{ Args: { "_venueid": string }; Returns: boolean
                           },
"mark_read":
{ Args: { "_message": string }; Returns: undefined
                           },
"mark_submission_done":
{ Args: { "_mint_purpose_template": string,"_payment_purpose_template": string,"_submission_id": string }; Returns: Json
                           },
"mark_volunteer_digests_checked":
{ Args: { "_scholars": (string)[] }; Returns: number
                           },
"match_assignments":
{ Args: { "_name": string,"_role": string,"_scholar": string,"_venue": string }; Returns: Json
                           },
"merger_preview":
{ Args: { "_amount_from": number,"_amount_to": number,"_from": string,"_to": string }; Returns: Json
                           },
"mint_tokens":
{ Args: { "_amount": number,"_currency": string,"_purpose": string,"_to_venue": string }; Returns: Json
                           },
"my_conversations":
{ Args: { "_submission": string }; Returns: {
              "id": string,"kind": Database["public"]['Enums']["paper_conversation_kind"],"label_item": number,"label_set": Database["public"]['Enums']["reviewer_label_set"],"latest": string,"messages": number,"named": boolean,"open": boolean,"reviewer": string,"role_name": string,"side": Database["public"]['Enums']["paper_message_side"],"unread": number
            }[]
                           },
"my_decision":
{ Args: { "_submission": string }; Returns: {
              "decision": string,"letter": string,"note": string,"open": boolean,"part": Database["public"]['Enums']["decision_part"],"revision": number,"updated_at": string
            }[]
                           },
"my_offer_budget":
{ Args: { "_role": string }; Returns: {
              "offer_limit": number,"used": number
            }[]
                           },
"my_review_invitations":
{ Args: Record<PropertyKey, never>; Returns: {
              "id": string,"reply_by": string,"role": string,"title": string,"venue": string
            }[]
                           },
"my_reviews":
{ Args: { "_submission": string }; Returns: {
              "assignment": string,"decided_at": string,"draft": Json,"form": Json,"id": string,"label_item": number,"label_set": Database["public"]['Enums']["reviewer_label_set"],"message": string,"named": boolean,"named_to_authors": boolean,"open": boolean,"outcome": Database["public"]['Enums']["review_outcome"],"paid": boolean,"revision": number,"role_name": string,"separate": boolean,"submitted_at": string,"updated_at": string
            }[]
                           },
"my_submissions":
{ Args: Record<PropertyKey, never>; Returns: {
              "abstract": string | null,
"authors": (string)[],
"completed_at": string | null,
"created_at": string,
"expertise": string | null,
"externalid": string,
"hosted": boolean,
"id": string,
"imported": boolean,
"new_files_allowed": boolean,
"note": string | null,
"offers_closed": boolean,
"payments": (number)[],
"previous": string | null,
"previousid": string | null,
"stage": Database["public"]['Enums']["submission_stage"] | null,
"status": Database["public"]['Enums']["submission_status"],
"submission_type": string,
"submitter": string | null,
"title": string,
"transactions": (string)[],
"venue": string
            }[]
                          SetofOptions: {
        from: "*"
        to: "submissions"
        isOneToOne: false
        isSetofReturn: true
      } },
"my_thanks":
{ Args: { "_submission": string }; Returns: {
              "id": string
            }[]
                           },
"notification_allowed":
{ Args: { "_event": string,"_scholar": string }; Returns: boolean
                           },
"offer_notice_recipients":
{ Args: { "_role": string,"_submission": string }; Returns: string[]
                           },
"open_discussion":
{ Args: { "_submission": string }; Returns: undefined
                           },
"open_file":
{ Args: { "_file": string }; Returns: {
              "name": string
            }[]
                           },
"orcid_mirror_health":
{ Args: Record<PropertyKey, never>; Returns: Json
                           },
"paper_check":
{ Args: { "_submission": string }; Returns: {
              "checked_at": string,"checker": string,"revision": number,"ticked": (string)[]
            }[]
                           },
"paper_decisions":
{ Args: { "_submission": string }; Returns: {
              "decider": string,"due_at": string,"id": number,"letter": string,"name": string,"outcome": Database["public"]['Enums']["decision_outcome"],"reason": string,"released_at": string,"reviews": Json,"revision_cost": number,"revision_type": string
            }[]
                           },
"paper_email_wording":
{ Args: { "_submission": string }; Returns: {
              "body": string,"subject": string,"template": string
            }[]
                           },
"paper_extensions":
{ Args: { "_submission": string }; Returns: {
              "assignment": string,"created_at": string,"due_at": string,"id": string,"reason": string,"status": Database["public"]['Enums']["extension_status"]
            }[]
                           },
"paper_files":
{ Args: { "_submission": string }; Returns: {
              "alternative": boolean,"audience": Database["public"]['Enums']["submission_question_audience"],"format": Database["public"]['Enums']["file_format"],"id": string,"kind": string,"kind_name": string,"name": string,"original_name": string,"ready_at": string,"since_assigned": boolean,"size": number,"version": number
            }[]
                           },
"paper_invitations":
{ Args: { "_submission": string }; Returns: {
              "created_at": string,"delivery": string,"due_at": string,"email": string,"id": string,"name": string,"note": string,"remind_at": string,"reminded_at": string,"reminder": Json,"reminder_off": boolean,"reply_by": string,"role": string,"scholar": string,"status": Database["public"]['Enums']["review_invitation_status"]
            }[]
                           },
"paper_letters":
{ Args: { "_submission": string }; Returns: {
              "body": string,"created_at": string,"id": string,"kind": Database["public"]['Enums']["submission_letter_kind"],"name": string,"writer": string
            }[]
                           },
"paper_recommendations":
{ Args: { "_submission": string }; Returns: {
              "created_at": string,"decision": string,"id": string,"letter": string,"name": string,"note": string,"outcome": Database["public"]['Enums']["decision_outcome"],"role_name": string,"writer": string
            }[]
                           },
"paper_reminders":
{ Args: { "_submission": string }; Returns: {
              "assignment": string,"kind": Database["public"]['Enums']["review_reminder_kind"],"message": Json,"off": boolean,"remind_at": string,"sent_at": string
            }[]
                           },
"paper_reply_to":
{ Args: { "_submission": string }; Returns: string
                           },
"paper_reviews":
{ Args: { "_submission": string }; Returns: {
              "answers": Json,"assignment": string,"conflicted": boolean,"decided_at": string,"hidden": boolean,"id": string,"label_item": number,"label_set": Database["public"]['Enums']["reviewer_label_set"],"message": string,"outcome": Database["public"]['Enums']["review_outcome"],"paid": boolean,"partial": boolean,"role": string,"role_name": string,"scholar": string,"submitted_at": string,"version": number,"whole": boolean
            }[]
                           },
"papers_needing_attention":
{ Args: { "_venue"?: string }; Returns: {
              "count": number,"need": string,"role": string,"role_name": string,"submission": string,"title": string,"venue": string
            }[]
                           },
"pass_check":
{ Args: { "_submission": string }; Returns: undefined
                           },
"pay_missed_work":
{ Args: { "_mint_purpose_template": string,"_payment_purpose_template": string,"_role": string,"_scholar": string,"_submission": string }; Returns: Json
                           },
"pending_email_verification":
{ Args: Record<PropertyKey, never>; Returns: Json
                           },
"person_name_key":
{ Args: { "_name": string }; Returns: string
                           },
"place_offer":
{ Args: { "_expertise": string,"_preference"?: string,"_role": string,"_submission": string }; Returns: string
                           },
"post_message":
{ Args: { "_body": string,"_conversation": string }; Returns: string
                           },
"propose_author_change":
{ Args: { "_people": Json,"_reason": string,"_submission": string }; Returns: string
                           },
"propose_exchange":
{ Args: { "_amount_from": number,"_amount_to": number,"_from": string,"_note": string,"_to": string }; Returns: Json
                           },
"propose_merger":
{ Args: { "_amount_from": number,"_amount_to": number,"_from": string,"_note": string,"_to": string }; Returns: Json
                           },
"propose_thanks":
{ Args: { "_message": string,"_submission": string }; Returns: Json
                           },
"queue_call_for_volunteers":
{ Args: { "_messages"?: Json,"_note": string,"_role": string }; Returns: Json
                           },
"queue_currency_digest":
{ Args: { "_args": (string)[],"_currency": string,"_scholar": string }; Returns: number
                           },
"queue_email":
{ Args: { "_args"?: (string)[],"_event": string,"_proposal"?: string,"_scholars"?: (string)[],"_submission"?: string,"_venue"?: string }; Returns: Json
                           },
"queue_exchange_reminders":
{ Args: Record<PropertyKey, never>; Returns: number
                           },
"queue_reminder_email":
{ Args: { "_args": (string)[],"_event": string,"_scholar": string,"_venue"?: string }; Returns: number
                           },
"queue_steward_email":
{ Args: { "_args"?: (string)[],"_event": string }; Returns: undefined
                           },
"queue_thanks_emails":
{ Args: { "_audience": string,"_messages"?: Json,"_thanks_id": string }; Returns: number
                           },
"queue_volunteer_digest":
{ Args: { "_args": (string)[],"_fingerprint": string,"_min_interval"?: string,"_scholar": string,"_venue"?: string }; Returns: number
                           },
"recommend_decision":
{ Args: { "_messages"?: Json,"_revision": number,"_submission": string }; Returns: undefined
                           },
"reconcile_email_delivery":
{ Args: Record<PropertyKey, never>; Returns: Json
                           },
"reconcile_ledger":
{ Args: { "_since"?: string }; Returns: Json
                           },
"refund_submissions":
{ Args: { "_messages"?: Json,"_purpose_template": string,"_submissions": (string)[],"_venue": string }; Returns: Json
                           },
"reject_file_upload":
{ Args: { "_file": string }; Returns: undefined
                           },
"reject_submission":
{ Args: { "_letter": string,"_messages"?: Json,"_mint_purpose_template": string,"_payment_purpose_template": string,"_refund": Database["public"]['Enums']["desk_reject_refund"],"_submission": string }; Returns: Json
                           },
"rejection_quote":
{ Args: { "_submission": string }; Returns: {
              "amount": number,"is_editor": boolean,"kept": number,"scholar": string
            }[]
                           },
"release_decision":
{ Args: { "_close"?: boolean,"_messages"?: Json,"_mint_purpose_template": string,"_pay"?: (string)[],"_payment_purpose_template": string,"_remove"?: (string)[],"_revision": number,"_submission": string,"_versions": (string)[] }; Returns: Json
                           },
"remind_payer":
{ Args: { "_messages"?: Json,"_transaction": string }; Returns: Json
                           },
"remove_draft_file":
{ Args: { "_file": string }; Returns: undefined
                           },
"remove_file_kind":
{ Args: { "_kind": string }; Returns: undefined
                           },
"remove_from_paper":
{ Args: { "_assignment": string,"_messages"?: Json }; Returns: undefined
                           },
"remove_volunteer":
{ Args: { "_messages"?: Json,"_volunteer_id": string }; Returns: Json
                           },
"replay_audit_log":
{ Args: { "_dry_run"?: boolean,"_from_seq"?: number }; Returns: Json
                           },
"report_volunteer_digest_backlog":
{ Args: { "_min_interval"?: string }; Returns: number
                           },
"request_accessible_version":
{ Args: { "_kind": string,"_submission": string }; Returns: undefined
                           },
"request_compensation":
{ Args: { "_externalid": string,"_role": string,"_venue": string }; Returns: Json
                           },
"request_email_verification":
{ Args: { "_email": string }; Returns: undefined
                           },
"request_extension":
{ Args: { "_assignment": string,"_due_at": string,"_reason"?: string }; Returns: undefined
                           },
"request_orcid_refresh":
{ Args: { "_force"?: boolean,"_scholars": (string)[] }; Returns: number
                           },
"request_token_return":
{ Args: { "_currency": string,"_note"?: string,"_scholar": string }; Returns: number
                           },
"reset_email_template":
{ Args: { "_template": string,"_venue": string }; Returns: undefined
                           },
"return_review":
{ Args: { "_due_at": string,"_message": string,"_messages"?: Json,"_review": string,"_version": number }; Returns: undefined
                           },
"return_submission":
{ Args: { "_letter": string,"_messages"?: Json,"_submission": string }; Returns: undefined
                           },
"review_awaits_answer":
{ Args: { "_assignment": string }; Returns: boolean
                           },
"review_history":
{ Args: { "_review": string }; Returns: {
              "answers": Json,"decisions": Json,"submitted_at": string,"version": number
            }[]
                           },
"review_invitation":
{ Args: { "_invitation": string }; Returns: Json
                           },
"review_is_owed":
{ Args: { "_assignment": string }; Returns: boolean
                           },
"save_corrections":
{ Args: { "_abstract": string,"_answers": Json,"_expertise": string,"_note": string,"_revision": number,"_submission": string,"_title": string }; Returns: number
                           },
"save_decision":
{ Args: { "_decision"?: string,"_letter"?: string,"_note"?: string,"_revision": number,"_submission": string }; Returns: {
              "revision": number,"updated_at": string
            }[]
                           },
"save_email_template":
{ Args: { "_body": string,"_subject": string,"_template": string,"_venue": string }; Returns: undefined
                           },
"save_review":
{ Args: { "_answers": Json,"_review": string,"_revision": number }; Returns: {
              "revision": number,"updated_at": string
            }[]
                           },
"save_submission_draft":
{ Args: { "_abstract": string,"_answers": Json,"_draft": string,"_expertise": string,"_note": string,"_people"?: Json,"_previous"?: string,"_revision": number,"_submission_type"?: string,"_title": string }; Returns: {
              "revision": number,"updated_at": string
            }[]
                           },
"scholar_approver_roles":
{ Args: Record<PropertyKey, never>; Returns: {
              "role": string
            }[]
                           },
"scholar_balances":
{ Args: { "_currency": string,"_scholars": (string)[] }; Returns: {
              "count": number,"scholar": string
            }[]
                           },
"scholar_identity":
{ Args: { "_meta": Json }; Returns: {
              "name": string,"orcid": string
            }[]
                           },
"scholar_tasks":
{ Args: Record<PropertyKey, never>; Returns: {
              "assignment": string,"priority": number,"role": string,"role_name": string,"state": string,"submission": string,"title": string,"venue": string
            }[]
                           },
"send_back":
{ Args: { "_revision": number,"_submission": string }; Returns: undefined
                           },
"send_venue_email":
{ Args: { "_args": (string)[],"_event": string,"_messages": Json,"_scholars": (string)[],"_submission": string }; Returns: Json
                           },
"send_venue_notice":
{ Args: { "_about": string,"_args": (string)[],"_event": string,"_messages": Json,"_scholars": (string)[] }; Returns: Json
                           },
"set_due_date":
{ Args: { "_assignment": string,"_due_at": string,"_messages"?: Json }; Returns: undefined
                           },
"set_reminder":
{ Args: { "_invitation": string,"_message": Json,"_send": boolean }; Returns: undefined
                           },
"set_review_reminder":
{ Args: { "_assignment": string,"_kind": Database["public"]['Enums']["review_reminder_kind"],"_message": Json,"_send": boolean }; Returns: undefined
                           },
"set_steward":
{ Args: { "_scholar": string,"_steward": boolean }; Returns: Json
                           },
"set_submission_open_to_volunteers":
{ Args: { "_open": boolean,"_submission": string }; Returns: undefined
                           },
"set_submissions_open_to_volunteers":
{ Args: { "_open": boolean,"_submissions": (string)[],"_venue": string }; Returns: Json
                           },
"set_venue_admins":
{ Args: { "_admins": (string)[],"_messages"?: Json,"_venue": string }; Returns: Json
                           },
"set_venue_hosting_enabled":
{ Args: { "_enabled": boolean,"_venue": string }; Returns: undefined
                           },
"set_venue_hosts_reviews":
{ Args: { "_hosts": boolean,"_venue": string }; Returns: undefined
                           },
"settle_disowned":
{ Args: { "_messages"?: Json,"_person": string,"_remove": boolean }; Returns: undefined
                           },
"site_origin":
{ Args: Record<PropertyKey, never>; Returns: string
                           },
"start_file_upload":
{ Args: { "_alternative"?: boolean,"_draft": string,"_kind": string,"_name": string,"_size": number }; Returns: string
                           },
"start_review":
{ Args: { "_assignment": string }; Returns: string
                           },
"start_version_upload":
{ Args: { "_alternative"?: boolean,"_kind": string,"_name": string,"_size": number,"_submission": string }; Returns: string
                           },
"steward_inbox":
{ Args: Record<PropertyKey, never>; Returns: string
                           },
"submission_authors":
{ Args: { "_submissions": (string)[] }; Returns: {
              "authors": (string)[],"id": string,"payments": (number)[],"transactions": (string)[]
            }[]
                           },
"submission_charges":
{ Args: { "_submissions": (string)[] }; Returns: {
              "id": string,"status": Database["public"]['Enums']["transaction_status"]
            }[]
                           },
"submission_has_editor":
{ Args: { "_submission": string }; Returns: boolean
                           },
"submission_offers_closed":
{ Args: { "_submission": string }; Returns: boolean
                           },
"submission_people_for":
{ Args: { "_submission": string }; Returns: {
              "affiliation": string,"delivery": string,"disowned": boolean,"email": string,"id": string,"invitation_expired": boolean,"invited_at": string,"name": string,"position": number,"scholar": string,"submitted": boolean
            }[]
                           },
"submit_draft":
{ Args: { "_draft": string,"_revision": number }; Returns: Json
                           },
"submit_review":
{ Args: { "_review": string,"_revision": number }; Returns: number
                           },
"take_balance_snapshot":
{ Args: { "_at"?: string }; Returns: number
                           },
"tick_check_item":
{ Args: { "_item": string,"_submission": string,"_ticked": boolean }; Returns: undefined
                           },
"tokens_as_of":
{ Args: { "_at"?: string }; Returns: {
              "currency": string,"scholar": string,"token": string,"venue": string
            }[]
                           },
"transaction_hidden":
{ Args: { "_submission": string,"_to_scholar": string }; Returns: boolean
                           },
"transfer_tokens":
{ Args: { "_amount": number,"_currency": string,"_from": string,"_from_kind": string,"_purpose": string,"_to": string,"_to_kind": string,"_transaction": string }; Returns: Json
                           },
"unmatched_name_scholars":
{ Args: { "_name": string,"_role": string,"_venue": string }; Returns: {
              "email": string,"id": string,"name": string,"orcid": string
            }[]
                           },
"venue_cover":
{ Args: { "_venue": string }; Returns: {
              "scholar": string
            }[]
                           },
"venue_email_wording":
{ Args: { "_venue": string }; Returns: {
              "body": string,"subject": string,"template": string
            }[]
                           },
"venue_reply_to":
{ Args: { "_venue": string }; Returns: string
                           },
"venue_submission_editors":
{ Args: { "_venue": string }; Returns: {
              "has_editor": boolean,"submission": string
            }[]
                           },
"venue_volunteer_counts":
{ Args: { "_venue": string }; Returns: {
              "role": string,"volunteer_count": number
            }[]
                           },
"verify_email":
{ Args: { "_token": string }; Returns: Json
                           },
"volunteer_digest_candidates":
{ Args: { "_cap"?: number,"_limit"?: number,"_min_interval"?: string }; Returns: {
              "digest": Json,"fingerprint": string,"scholar": string,"total": number,"venue": string
            }[]
                           },
"withdraw_exchange":
{ Args: { "_exchange": string }; Returns: undefined
                           },
"withdraw_message":
{ Args: { "_message": string }; Returns: undefined
                           },
"withdraw_submission":
{ Args: { "_submission": string }; Returns: string
                           },
"withhold_review":
{ Args: { "_messages"?: Json,"_mint_purpose_template": string,"_pay"?: boolean,"_payment_purpose_template": string,"_reason": string,"_review": string,"_version": number }; Returns: Json
                           }
          }
          Enums: {
            "accessibility_request_state": "open"|"added"|"closed","author_change_status": "proposed"|"approved"|"declined"|"cancelled","decision_outcome": "accept"|"revise"|"reject"|"desk_reject","decision_part": "none"|"recommends"|"decides","decision_sharing": "reviews"|"letter"|"outcome","desk_reject_refund": "partial"|"full"|"none","discussion_opening": "submitted"|"complete"|"editor"|"never","discussion_readiness": "ready"|"waiting"|"separate"|"never","exchange_kind": "rate"|"merger","exchange_status": "proposed"|"active"|"declined"|"withdrawn"|"ended"|"replaced"|"merging"|"merged","extension_status": "open"|"agreed"|"declined","file_format": "pdf"|"docx"|"odt"|"xlsx"|"csv"|"txt"|"png"|"jpg"|"zip","file_state": "pending"|"ready","invited": "invited"|"accepted"|"declined","paper_conversation_kind": "editors"|"authors"|"reviewers"|"private","paper_files_status": "open"|"locked"|"allowed"|"closed","paper_message_side": "editor"|"reviewer"|"author","pdf_report_setting": "off"|"advice"|"acknowledge","review_audience": "editors"|"reviewers"|"authors","review_invitation_status": "invited"|"accepted"|"declined"|"conflicted"|"cancelled","review_outcome": "accepted"|"returned"|"withheld","review_question_kind": "text"|"scale"|"choice","review_reminder_kind": "due_soon"|"overdue"|"editors","reviewer_label_set": "numbers"|"letters"|"animals"|"fruits","submission_letter_kind": "returned"|"rejected","submission_question_audience": "editors"|"assigned","submission_question_kind": "text"|"choice"|"statement","submission_stage": "submitted"|"withdrawn"|"returned"|"checked"|"rejected"|"decided","submission_status": "reviewing"|"done","thanks_status": "proposed"|"approved"|"declined","token_op": "mint"|"move"|"burn","transaction_status": "proposed"|"approved"|"declined","volunteer_visibility": "all"|"completed"|"none"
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
  "graphql_public": {
          Enums: {
            
          }
        },"public": {
          Enums: {
            "accessibility_request_state": ["open", "added", "closed"],"author_change_status": ["proposed", "approved", "declined", "cancelled"],"decision_outcome": ["accept", "revise", "reject", "desk_reject"],"decision_part": ["none", "recommends", "decides"],"decision_sharing": ["reviews", "letter", "outcome"],"desk_reject_refund": ["partial", "full", "none"],"discussion_opening": ["submitted", "complete", "editor", "never"],"discussion_readiness": ["ready", "waiting", "separate", "never"],"exchange_kind": ["rate", "merger"],"exchange_status": ["proposed", "active", "declined", "withdrawn", "ended", "replaced", "merging", "merged"],"extension_status": ["open", "agreed", "declined"],"file_format": ["pdf", "docx", "odt", "xlsx", "csv", "txt", "png", "jpg", "zip"],"file_state": ["pending", "ready"],"invited": ["invited", "accepted", "declined"],"paper_conversation_kind": ["editors", "authors", "reviewers", "private"],"paper_files_status": ["open", "locked", "allowed", "closed"],"paper_message_side": ["editor", "reviewer", "author"],"pdf_report_setting": ["off", "advice", "acknowledge"],"review_audience": ["editors", "reviewers", "authors"],"review_invitation_status": ["invited", "accepted", "declined", "conflicted", "cancelled"],"review_outcome": ["accepted", "returned", "withheld"],"review_question_kind": ["text", "scale", "choice"],"review_reminder_kind": ["due_soon", "overdue", "editors"],"reviewer_label_set": ["numbers", "letters", "animals", "fruits"],"submission_letter_kind": ["returned", "rejected"],"submission_question_audience": ["editors", "assigned"],"submission_question_kind": ["text", "choice", "statement"],"submission_stage": ["submitted", "withdrawn", "returned", "checked", "rejected", "decided"],"submission_status": ["reviewing", "done"],"thanks_status": ["proposed", "approved", "declined"],"token_op": ["mint", "move", "burn"],"transaction_status": ["proposed", "approved", "declined"],"volunteer_visibility": ["all", "completed", "none"]
          }
        }
} as const
