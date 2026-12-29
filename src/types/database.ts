export type Json =
  | string
  | number
  | boolean
  | null
  | { [key: string]: Json | undefined }
  | Json[]

export type Database = {
  // Allows to automatically instantiate createClient with right options
  // instead of createClient<Database, { PostgrestVersion: 'XX' }>(URL, KEY)
  __InternalSupabase: {
    PostgrestVersion: "17.1"
  }
  public: {
    Tables: {
      bank_deposits: {
        Row: {
          closed_at: string | null
          created_at: string
          id: string
          interest_earned_credits: number
          next_interest_at: string
          player_id: string
          principal_credits: number
          ship_id: string
          system_x: number
          system_y: number
          system_z: number
        }
        ComputedFields: never
        Insert: {
          closed_at?: string | null
          created_at?: string
          id?: string
          interest_earned_credits?: number
          next_interest_at: string
          player_id: string
          principal_credits: number
          ship_id: string
          system_x: number
          system_y: number
          system_z: number
        }
        Update: {
          closed_at?: string | null
          created_at?: string
          id?: string
          interest_earned_credits?: number
          next_interest_at?: string
          player_id?: string
          principal_credits?: number
          ship_id?: string
          system_x?: number
          system_y?: number
          system_z?: number
        }
        Relationships: [
          {
            foreignKeyName: "bank_deposits_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ship_hull_integrity"
            referencedColumns: ["ship_id"]
          },
          {
            foreignKeyName: "bank_deposits_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ships"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bank_deposits_system_x_system_y_system_z_fkey"
            columns: ["system_x", "system_y", "system_z"]
            isOneToOne: false
            referencedRelation: "bank_treasuries"
            referencedColumns: ["system_x", "system_y", "system_z"]
          },
        ]
      }
      bank_loans: {
        Row: {
          created_at: string
          grace_period_ends_at: string | null
          id: string
          interest_charged_credits: number
          interest_outstanding_credits: number
          next_interest_at: string
          original_principal_credits: number
          paid_at: string | null
          player_id: string
          principal_outstanding_credits: number
          ship_id: string
          status: string
          system_x: number
          system_y: number
          system_z: number
        }
        ComputedFields: never
        Insert: {
          created_at?: string
          grace_period_ends_at?: string | null
          id?: string
          interest_charged_credits?: number
          interest_outstanding_credits?: number
          next_interest_at: string
          original_principal_credits: number
          paid_at?: string | null
          player_id: string
          principal_outstanding_credits: number
          ship_id: string
          status?: string
          system_x: number
          system_y: number
          system_z: number
        }
        Update: {
          created_at?: string
          grace_period_ends_at?: string | null
          id?: string
          interest_charged_credits?: number
          interest_outstanding_credits?: number
          next_interest_at?: string
          original_principal_credits?: number
          paid_at?: string | null
          player_id?: string
          principal_outstanding_credits?: number
          ship_id?: string
          status?: string
          system_x?: number
          system_y?: number
          system_z?: number
        }
        Relationships: [
          {
            foreignKeyName: "bank_loans_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ship_hull_integrity"
            referencedColumns: ["ship_id"]
          },
          {
            foreignKeyName: "bank_loans_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ships"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bank_loans_system_x_system_y_system_z_fkey"
            columns: ["system_x", "system_y", "system_z"]
            isOneToOne: false
            referencedRelation: "bank_treasuries"
            referencedColumns: ["system_x", "system_y", "system_z"]
          },
        ]
      }
      bank_transactions: {
        Row: {
          amount_credits: number
          created_at: string
          deposit_id: string | null
          event_type: string
          id: number
          loan_id: string | null
          metadata: NonNullable<Json>
          player_id: string | null
          ship_delta_credits: number
          ship_id: string | null
          system_x: number
          system_y: number
          system_z: number
          treasury_delta_credits: number
        }
        ComputedFields: never
        Insert: {
          amount_credits: number
          created_at?: string
          deposit_id?: string | null
          event_type: string
          id?: never
          loan_id?: string | null
          metadata?: NonNullable<Json>
          player_id?: string | null
          ship_delta_credits?: number
          ship_id?: string | null
          system_x: number
          system_y: number
          system_z: number
          treasury_delta_credits?: number
        }
        Update: {
          amount_credits?: number
          created_at?: string
          deposit_id?: string | null
          event_type?: string
          id?: never
          loan_id?: string | null
          metadata?: NonNullable<Json>
          player_id?: string | null
          ship_delta_credits?: number
          ship_id?: string | null
          system_x?: number
          system_y?: number
          system_z?: number
          treasury_delta_credits?: number
        }
        Relationships: [
          {
            foreignKeyName: "bank_transactions_deposit_id_fkey"
            columns: ["deposit_id"]
            isOneToOne: false
            referencedRelation: "bank_deposits"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bank_transactions_loan_id_fkey"
            columns: ["loan_id"]
            isOneToOne: false
            referencedRelation: "bank_loans"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bank_transactions_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ship_hull_integrity"
            referencedColumns: ["ship_id"]
          },
          {
            foreignKeyName: "bank_transactions_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ships"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bank_transactions_system_x_system_y_system_z_fkey"
            columns: ["system_x", "system_y", "system_z"]
            isOneToOne: false
            referencedRelation: "bank_treasuries"
            referencedColumns: ["system_x", "system_y", "system_z"]
          },
        ]
      }
      bank_treasuries: {
        Row: {
          deposit_interest_rate_percent: number
          deposit_rate_direction: string
          last_weekly_direction: string
          last_weekly_ratio: number | null
          last_weekly_snapshot_at: string
          loan_interest_rate_percent: number
          loan_rate_direction: string
          next_weekly_snapshot_at: string
          previous_deposit_interest_rate_percent: number
          previous_loan_interest_rate_percent: number
          system_x: number
          system_y: number
          system_z: number
          treasury_credits: number
          updated_at: string
          weekly_comparison_ready: boolean
          weekly_reference_credits: number
        }
        ComputedFields: never
        Insert: {
          deposit_interest_rate_percent: number
          deposit_rate_direction?: string
          last_weekly_direction?: string
          last_weekly_ratio?: number | null
          last_weekly_snapshot_at?: string
          loan_interest_rate_percent: number
          loan_rate_direction?: string
          next_weekly_snapshot_at: string
          previous_deposit_interest_rate_percent: number
          previous_loan_interest_rate_percent: number
          system_x: number
          system_y: number
          system_z: number
          treasury_credits: number
          updated_at?: string
          weekly_comparison_ready?: boolean
          weekly_reference_credits: number
        }
        Update: {
          deposit_interest_rate_percent?: number
          deposit_rate_direction?: string
          last_weekly_direction?: string
          last_weekly_ratio?: number | null
          last_weekly_snapshot_at?: string
          loan_interest_rate_percent?: number
          loan_rate_direction?: string
          next_weekly_snapshot_at?: string
          previous_deposit_interest_rate_percent?: number
          previous_loan_interest_rate_percent?: number
          system_x?: number
          system_y?: number
          system_z?: number
          treasury_credits?: number
          updated_at?: string
          weekly_comparison_ready?: boolean
          weekly_reference_credits?: number
        }
        Relationships: [
          {
            foreignKeyName: "bank_treasuries_system_x_system_y_system_z_fkey"
            columns: ["system_x", "system_y", "system_z"]
            isOneToOne: true
            referencedRelation: "systems"
            referencedColumns: ["x", "y", "z"]
          },
        ]
      }
      crew_members: {
        Row: {
          assigned_ship_id: string | null
          career_earnings_credits: number
          class_code: string
          created_at: string
          experience_points: number
          hired_at: string
          hired_system_x: number
          hired_system_y: number
          hired_system_z: number
          hiring_cost_credits: number
          id: string
          level: number
          owner_player_id: string
          personal_credits: number
          personal_name: string
          professional_title: string
          salary_arrears_credits: number
          status: string
        }
        ComputedFields: never
        Insert: {
          assigned_ship_id?: string | null
          career_earnings_credits?: number
          class_code: string
          created_at?: string
          experience_points?: number
          hired_at?: string
          hired_system_x: number
          hired_system_y: number
          hired_system_z: number
          hiring_cost_credits: number
          id?: string
          level: number
          owner_player_id: string
          personal_credits?: number
          personal_name: string
          professional_title: string
          salary_arrears_credits?: number
          status?: string
        }
        Update: {
          assigned_ship_id?: string | null
          career_earnings_credits?: number
          class_code?: string
          created_at?: string
          experience_points?: number
          hired_at?: string
          hired_system_x?: number
          hired_system_y?: number
          hired_system_z?: number
          hiring_cost_credits?: number
          id?: string
          level?: number
          owner_player_id?: string
          personal_credits?: number
          personal_name?: string
          professional_title?: string
          salary_arrears_credits?: number
          status?: string
        }
        Relationships: [
          {
            foreignKeyName: "crew_members_assigned_ship_id_fkey"
            columns: ["assigned_ship_id"]
            isOneToOne: false
            referencedRelation: "ship_hull_integrity"
            referencedColumns: ["ship_id"]
          },
          {
            foreignKeyName: "crew_members_assigned_ship_id_fkey"
            columns: ["assigned_ship_id"]
            isOneToOne: false
            referencedRelation: "ships"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "crew_members_hired_system_fkey"
            columns: ["hired_system_x", "hired_system_y", "hired_system_z"]
            isOneToOne: false
            referencedRelation: "systems"
            referencedColumns: ["x", "y", "z"]
          },
          {
            foreignKeyName: "crew_members_owner_player_id_fkey"
            columns: ["owner_player_id"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
        ]
      }
      goods: {
        Row: {
          branch: string
          bulk_density_kg_m3: number | null
          cargo_volume_m3: number
          category: string
          code: string
          discovery_class: string | null
          food_auto_priority: number | null
          food_units_per_item: number | null
          fuel_type: string | null
          functional_type: string
          generation: number
          market_buyable: boolean
          mineral_rarity: string | null
          name: string
          physical_state: string
          probe_type: string | null
          quantity_unit: string
          reference_price_credits: number
          sales_channel: string
          water_units_per_item: number | null
        }
        ComputedFields: never
        Insert: {
          branch: string
          bulk_density_kg_m3?: number | null
          cargo_volume_m3: number
          category?: string
          code: string
          discovery_class?: string | null
          food_auto_priority?: number | null
          food_units_per_item?: number | null
          fuel_type?: string | null
          functional_type?: string
          generation?: number
          market_buyable?: boolean
          mineral_rarity?: string | null
          name: string
          physical_state: string
          probe_type?: string | null
          quantity_unit: string
          reference_price_credits: number
          sales_channel?: string
          water_units_per_item?: number | null
        }
        Update: {
          branch?: string
          bulk_density_kg_m3?: number | null
          cargo_volume_m3?: number
          category?: string
          code?: string
          discovery_class?: string | null
          food_auto_priority?: number | null
          food_units_per_item?: number | null
          fuel_type?: string | null
          functional_type?: string
          generation?: number
          market_buyable?: boolean
          mineral_rarity?: string | null
          name?: string
          physical_state?: string
          probe_type?: string | null
          quantity_unit?: string
          reference_price_credits?: number
          sales_channel?: string
          water_units_per_item?: number | null
        }
        Relationships: []
      }
      interstellar_carrier_reservations: {
        Row: {
          arrival_x: number
          arrival_y: number
          arrival_z: number
          boarded_at: string | null
          boarding_source: string
          cancelled_at: string | null
          carrier_id: string
          completed_at: string | null
          cycle_started_at: string
          departed_at: string | null
          departure_port_side: string
          departure_x: number
          departure_y: number
          departure_z: number
          disembarked_at: string | null
          expired_at: string | null
          id: string
          player_id: string
          refunded_credits: number
          reservation_expires_at: string
          reserved_at: string
          ship_id: string
          status: string
          ticket_fare_credits: number
        }
        ComputedFields: never
        Insert: {
          arrival_x: number
          arrival_y: number
          arrival_z: number
          boarded_at?: string | null
          boarding_source?: string
          cancelled_at?: string | null
          carrier_id: string
          completed_at?: string | null
          cycle_started_at: string
          departed_at?: string | null
          departure_port_side: string
          departure_x: number
          departure_y: number
          departure_z: number
          disembarked_at?: string | null
          expired_at?: string | null
          id?: string
          player_id: string
          refunded_credits?: number
          reservation_expires_at: string
          reserved_at?: string
          ship_id: string
          status?: string
          ticket_fare_credits: number
        }
        Update: {
          arrival_x?: number
          arrival_y?: number
          arrival_z?: number
          boarded_at?: string | null
          boarding_source?: string
          cancelled_at?: string | null
          carrier_id?: string
          completed_at?: string | null
          cycle_started_at?: string
          departed_at?: string | null
          departure_port_side?: string
          departure_x?: number
          departure_y?: number
          departure_z?: number
          disembarked_at?: string | null
          expired_at?: string | null
          id?: string
          player_id?: string
          refunded_credits?: number
          reservation_expires_at?: string
          reserved_at?: string
          ship_id?: string
          status?: string
          ticket_fare_credits?: number
        }
        Relationships: [
          {
            foreignKeyName: "interstellar_carrier_reservations_carrier_id_fkey"
            columns: ["carrier_id"]
            isOneToOne: false
            referencedRelation: "interstellar_carriers"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "interstellar_carrier_reservations_player_id_fkey"
            columns: ["player_id"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "interstellar_carrier_reservations_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ship_hull_integrity"
            referencedColumns: ["ship_id"]
          },
          {
            foreignKeyName: "interstellar_carrier_reservations_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ships"
            referencedColumns: ["id"]
          },
        ]
      }
      interstellar_carrier_walkup_queue: {
        Row: {
          boarded_at: string | null
          carrier_id: string
          closed_at: string | null
          cycle_started_at: string
          departure_port_side: string
          failure_code: string | null
          id: string
          player_id: string
          queue_number: number
          queued_at: string
          reservation_id: string | null
          ship_id: string
          status: string
        }
        ComputedFields: never
        Insert: {
          boarded_at?: string | null
          carrier_id: string
          closed_at?: string | null
          cycle_started_at: string
          departure_port_side: string
          failure_code?: string | null
          id?: string
          player_id: string
          queue_number?: never
          queued_at?: string
          reservation_id?: string | null
          ship_id: string
          status?: string
        }
        Update: {
          boarded_at?: string | null
          carrier_id?: string
          closed_at?: string | null
          cycle_started_at?: string
          departure_port_side?: string
          failure_code?: string | null
          id?: string
          player_id?: string
          queue_number?: never
          queued_at?: string
          reservation_id?: string | null
          ship_id?: string
          status?: string
        }
        Relationships: [
          {
            foreignKeyName: "interstellar_carrier_walkup_queue_carrier_id_fkey"
            columns: ["carrier_id"]
            isOneToOne: false
            referencedRelation: "interstellar_carriers"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "interstellar_carrier_walkup_queue_player_id_fkey"
            columns: ["player_id"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "interstellar_carrier_walkup_queue_reservation_id_fkey"
            columns: ["reservation_id"]
            isOneToOne: true
            referencedRelation: "interstellar_carrier_reservations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "interstellar_carrier_walkup_queue_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ship_hull_integrity"
            referencedColumns: ["ship_id"]
          },
          {
            foreignKeyName: "interstellar_carrier_walkup_queue_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ships"
            referencedColumns: ["id"]
          },
        ]
      }
      interstellar_carriers: {
        Row: {
          a_x: number
          a_y: number
          a_z: number
          b_x: number
          b_y: number
          b_z: number
          current_port_side: string
          fare_from_a_credits: number | null
          fare_from_b_credits: number | null
          id: string
          passenger_count: number
          phase: string
          phase_started_at: string
          reservation_revision: number
          seat_capacity: number
        }
        ComputedFields: never
        Insert: {
          a_x: number
          a_y: number
          a_z: number
          b_x: number
          b_y: number
          b_z: number
          current_port_side?: string
          fare_from_a_credits?: number | null
          fare_from_b_credits?: number | null
          id?: string
          passenger_count?: number
          phase?: string
          phase_started_at?: string
          reservation_revision?: number
          seat_capacity?: number
        }
        Update: {
          a_x?: number
          a_y?: number
          a_z?: number
          b_x?: number
          b_y?: number
          b_z?: number
          current_port_side?: string
          fare_from_a_credits?: number | null
          fare_from_b_credits?: number | null
          id?: string
          passenger_count?: number
          phase?: string
          phase_started_at?: string
          reservation_revision?: number
          seat_capacity?: number
        }
        Relationships: [
          {
            foreignKeyName: "interstellar_carriers_endpoint_a_fkey"
            columns: ["a_x", "a_y", "a_z"]
            isOneToOne: false
            referencedRelation: "systems"
            referencedColumns: ["x", "y", "z"]
          },
          {
            foreignKeyName: "interstellar_carriers_endpoint_b_fkey"
            columns: ["b_x", "b_y", "b_z"]
            isOneToOne: false
            referencedRelation: "systems"
            referencedColumns: ["x", "y", "z"]
          },
        ]
      }
      market_transactions: {
        Row: {
          cargo_volume_m3: number
          created_at: string
          good_code: string
          id: string
          planet_number: number
          quantity: number
          ship_id: string
          side: string
          system_x: number
          system_y: number
          system_z: number
          total_credits: number
          unit_price_credits: number
        }
        ComputedFields: never
        Insert: {
          cargo_volume_m3: number
          created_at?: string
          good_code: string
          id?: string
          planet_number: number
          quantity: number
          ship_id: string
          side: string
          system_x: number
          system_y: number
          system_z: number
          total_credits: number
          unit_price_credits: number
        }
        Update: {
          cargo_volume_m3?: number
          created_at?: string
          good_code?: string
          id?: string
          planet_number?: number
          quantity?: number
          ship_id?: string
          side?: string
          system_x?: number
          system_y?: number
          system_z?: number
          total_credits?: number
          unit_price_credits?: number
        }
        Relationships: [
          {
            foreignKeyName: "market_transactions_good_code_fkey"
            columns: ["good_code"]
            isOneToOne: false
            referencedRelation: "goods"
            referencedColumns: ["code"]
          },
          {
            foreignKeyName: "market_transactions_planet_fkey"
            columns: ["system_x", "system_y", "system_z", "planet_number"]
            isOneToOne: false
            referencedRelation: "planets"
            referencedColumns: [
              "system_x",
              "system_y",
              "system_z",
              "planet_number",
            ]
          },
          {
            foreignKeyName: "market_transactions_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ship_hull_integrity"
            referencedColumns: ["ship_id"]
          },
          {
            foreignKeyName: "market_transactions_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ships"
            referencedColumns: ["id"]
          },
        ]
      }
      p2p_market_fills: {
        Row: {
          buy_order_id: string
          buyer_player_id: string
          buyer_ship_id: string
          commission_credits: number
          commission_rate_percent: number
          created_at: string
          good_code: string
          gross_credits: number
          id: string
          port_planet_number: number
          quantity: number
          sell_order_id: string
          seller_net_credits: number
          seller_player_id: string
          seller_ship_id: string
          system_x: number
          system_y: number
          system_z: number
          unit_price_credits: number
        }
        ComputedFields: never
        Insert: {
          buy_order_id: string
          buyer_player_id: string
          buyer_ship_id: string
          commission_credits: number
          commission_rate_percent: number
          created_at?: string
          good_code: string
          gross_credits: number
          id?: string
          port_planet_number: number
          quantity: number
          sell_order_id: string
          seller_net_credits: number
          seller_player_id: string
          seller_ship_id: string
          system_x: number
          system_y: number
          system_z: number
          unit_price_credits: number
        }
        Update: {
          buy_order_id?: string
          buyer_player_id?: string
          buyer_ship_id?: string
          commission_credits?: number
          commission_rate_percent?: number
          created_at?: string
          good_code?: string
          gross_credits?: number
          id?: string
          port_planet_number?: number
          quantity?: number
          sell_order_id?: string
          seller_net_credits?: number
          seller_player_id?: string
          seller_ship_id?: string
          system_x?: number
          system_y?: number
          system_z?: number
          unit_price_credits?: number
        }
        Relationships: [
          {
            foreignKeyName: "p2p_market_fills_buy_order_id_fkey"
            columns: ["buy_order_id"]
            isOneToOne: false
            referencedRelation: "p2p_market_orders"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "p2p_market_fills_buyer_player_id_fkey"
            columns: ["buyer_player_id"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "p2p_market_fills_buyer_ship_id_fkey"
            columns: ["buyer_ship_id"]
            isOneToOne: false
            referencedRelation: "ship_hull_integrity"
            referencedColumns: ["ship_id"]
          },
          {
            foreignKeyName: "p2p_market_fills_buyer_ship_id_fkey"
            columns: ["buyer_ship_id"]
            isOneToOne: false
            referencedRelation: "ships"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "p2p_market_fills_good_code_fkey"
            columns: ["good_code"]
            isOneToOne: false
            referencedRelation: "goods"
            referencedColumns: ["code"]
          },
          {
            foreignKeyName: "p2p_market_fills_sell_order_id_fkey"
            columns: ["sell_order_id"]
            isOneToOne: false
            referencedRelation: "p2p_market_orders"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "p2p_market_fills_seller_player_id_fkey"
            columns: ["seller_player_id"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "p2p_market_fills_seller_ship_id_fkey"
            columns: ["seller_ship_id"]
            isOneToOne: false
            referencedRelation: "ship_hull_integrity"
            referencedColumns: ["ship_id"]
          },
          {
            foreignKeyName: "p2p_market_fills_seller_ship_id_fkey"
            columns: ["seller_ship_id"]
            isOneToOne: false
            referencedRelation: "ships"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "p2p_market_fills_system_fkey"
            columns: ["system_x", "system_y", "system_z"]
            isOneToOne: false
            referencedRelation: "systems"
            referencedColumns: ["x", "y", "z"]
          },
        ]
      }
      p2p_market_orders: {
        Row: {
          created_at: string
          escrow_credits: number
          good_code: string
          id: string
          limit_price_credits: number
          player_id: string
          port_planet_number: number
          quantity_cancelled: number
          quantity_remaining: number
          quantity_total: number
          request_id: string
          ship_id: string
          side: string
          status: string
          system_x: number
          system_y: number
          system_z: number
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          created_at?: string
          escrow_credits?: number
          good_code: string
          id?: string
          limit_price_credits: number
          player_id: string
          port_planet_number: number
          quantity_cancelled?: number
          quantity_remaining: number
          quantity_total: number
          request_id: string
          ship_id: string
          side: string
          status?: string
          system_x: number
          system_y: number
          system_z: number
          updated_at?: string
        }
        Update: {
          created_at?: string
          escrow_credits?: number
          good_code?: string
          id?: string
          limit_price_credits?: number
          player_id?: string
          port_planet_number?: number
          quantity_cancelled?: number
          quantity_remaining?: number
          quantity_total?: number
          request_id?: string
          ship_id?: string
          side?: string
          status?: string
          system_x?: number
          system_y?: number
          system_z?: number
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "p2p_market_orders_good_code_fkey"
            columns: ["good_code"]
            isOneToOne: false
            referencedRelation: "goods"
            referencedColumns: ["code"]
          },
          {
            foreignKeyName: "p2p_market_orders_player_id_fkey"
            columns: ["player_id"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "p2p_market_orders_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ship_hull_integrity"
            referencedColumns: ["ship_id"]
          },
          {
            foreignKeyName: "p2p_market_orders_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ships"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "p2p_market_orders_system_fkey"
            columns: ["system_x", "system_y", "system_z"]
            isOneToOne: false
            referencedRelation: "systems"
            referencedColumns: ["x", "y", "z"]
          },
        ]
      }
      planetary_demand_missions: {
        Row: {
          accepted_at: string | null
          created_at: string
          delivered_quantity: number
          description: string
          destination_planet: number
          good_code: string | null
          id: string
          mission_name: string
          mission_type: string
          player_id: string | null
          quantity: number
          reward_credits: number
          reward_reserved_credits: number
          status: string
          system_x: number
          system_y: number
          system_z: number
        }
        ComputedFields: never
        Insert: {
          accepted_at?: string | null
          created_at?: string
          delivered_quantity?: number
          description: string
          destination_planet: number
          good_code?: string | null
          id?: string
          mission_name: string
          mission_type?: string
          player_id?: string | null
          quantity?: number
          reward_credits: number
          reward_reserved_credits?: number
          status?: string
          system_x: number
          system_y: number
          system_z: number
        }
        Update: {
          accepted_at?: string | null
          created_at?: string
          delivered_quantity?: number
          description?: string
          destination_planet?: number
          good_code?: string | null
          id?: string
          mission_name?: string
          mission_type?: string
          player_id?: string | null
          quantity?: number
          reward_credits?: number
          reward_reserved_credits?: number
          status?: string
          system_x?: number
          system_y?: number
          system_z?: number
        }
        Relationships: [
          {
            foreignKeyName: "planetary_demand_missions_destination_fkey"
            columns: ["system_x", "system_y", "system_z", "destination_planet"]
            isOneToOne: false
            referencedRelation: "planets"
            referencedColumns: [
              "system_x",
              "system_y",
              "system_z",
              "planet_number",
            ]
          },
          {
            foreignKeyName: "planetary_demand_missions_good_code_fkey"
            columns: ["good_code"]
            isOneToOne: false
            referencedRelation: "goods"
            referencedColumns: ["code"]
          },
          {
            foreignKeyName: "planetary_demand_missions_player_id_fkey"
            columns: ["player_id"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "planetary_demand_missions_system_fkey"
            columns: ["system_x", "system_y", "system_z"]
            isOneToOne: false
            referencedRelation: "systems"
            referencedColumns: ["x", "y", "z"]
          },
        ]
      }
      planetary_npc_rescue_details: {
        Row: {
          completed_at: string | null
          condition_class: string
          condition_multiplier: number
          coordinate: string
          distance_multiplier: number
          generation: number
          hull_integrity: number
          mission_id: string
          reference_planet_number: number
          rescue_trip_id: string | null
          ship_name: string
          side: string
          system_x: number
          system_y: number
          system_z: number
          target_status: string
          towed_at: string | null
          towed_by_ship_id: string | null
        }
        ComputedFields: never
        Insert: {
          completed_at?: string | null
          condition_class: string
          condition_multiplier: number
          coordinate: string
          distance_multiplier: number
          generation: number
          hull_integrity: number
          mission_id: string
          reference_planet_number: number
          rescue_trip_id?: string | null
          ship_name: string
          side: string
          system_x: number
          system_y: number
          system_z: number
          target_status?: string
          towed_at?: string | null
          towed_by_ship_id?: string | null
        }
        Update: {
          completed_at?: string | null
          condition_class?: string
          condition_multiplier?: number
          coordinate?: string
          distance_multiplier?: number
          generation?: number
          hull_integrity?: number
          mission_id?: string
          reference_planet_number?: number
          rescue_trip_id?: string | null
          ship_name?: string
          side?: string
          system_x?: number
          system_y?: number
          system_z?: number
          target_status?: string
          towed_at?: string | null
          towed_by_ship_id?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "planetary_npc_rescue_details_mission_id_fkey"
            columns: ["mission_id"]
            isOneToOne: true
            referencedRelation: "planetary_demand_missions"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "planetary_npc_rescue_details_rescue_trip_id_fkey"
            columns: ["rescue_trip_id"]
            isOneToOne: false
            referencedRelation: "ship_interplanetary_travels"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "planetary_npc_rescue_details_towed_by_ship_id_fkey"
            columns: ["towed_by_ship_id"]
            isOneToOne: false
            referencedRelation: "ship_hull_integrity"
            referencedColumns: ["ship_id"]
          },
          {
            foreignKeyName: "planetary_npc_rescue_details_towed_by_ship_id_fkey"
            columns: ["towed_by_ship_id"]
            isOneToOne: false
            referencedRelation: "ships"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "planetary_npc_rescue_reference_planet_fkey"
            columns: [
              "system_x",
              "system_y",
              "system_z",
              "reference_planet_number",
            ]
            isOneToOne: false
            referencedRelation: "planets"
            referencedColumns: [
              "system_x",
              "system_y",
              "system_z",
              "planet_number",
            ]
          },
        ]
      }
      planetary_travel_config: {
        Row: {
          fuel_per_distance: number | null
          orbital_time_unit_seconds: number | null
          ship_speed: number | null
          singleton: boolean
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          fuel_per_distance?: number | null
          orbital_time_unit_seconds?: number | null
          ship_speed?: number | null
          singleton?: boolean
          updated_at?: string
        }
        Update: {
          fuel_per_distance?: number | null
          orbital_time_unit_seconds?: number | null
          ship_speed?: number | null
          singleton?: boolean
          updated_at?: string
        }
        Relationships: []
      }
      planets: {
        Row: {
          initial_phase: number
          name: string
          orbital_radius: number
          planet_number: number
          secondary_vocations: string[]
          system_x: number
          system_y: number
          system_z: number
          vocation: string
        }
        ComputedFields: never
        Insert: {
          initial_phase: number
          name: string
          orbital_radius: number
          planet_number: number
          secondary_vocations?: string[]
          system_x: number
          system_y: number
          system_z: number
          vocation: string
        }
        Update: {
          initial_phase?: number
          name?: string
          orbital_radius?: number
          planet_number?: number
          secondary_vocations?: string[]
          system_x?: number
          system_y?: number
          system_z?: number
          vocation?: string
        }
        Relationships: [
          {
            foreignKeyName: "planets_system_fkey"
            columns: ["system_x", "system_y", "system_z"]
            isOneToOne: false
            referencedRelation: "systems"
            referencedColumns: ["x", "y", "z"]
          },
        ]
      }
      profiles: {
        Row: {
          created_at: string
          faction: string
          id: string
          username: string | null
        }
        ComputedFields: never
        Insert: {
          created_at?: string
          faction?: string
          id: string
          username?: string | null
        }
        Update: {
          created_at?: string
          faction?: string
          id?: string
          username?: string | null
        }
        Relationships: []
      }
      recruitment_agency_slots: {
        Row: {
          candidate_id: string | null
          class_code: string
          created_at: string
          hiring_cost_credits: number | null
          level: number | null
          personal_name: string | null
          professional_title: string | null
          restock_at: string | null
          system_x: number
          system_y: number
          system_z: number
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          candidate_id?: string | null
          class_code: string
          created_at?: string
          hiring_cost_credits?: number | null
          level?: number | null
          personal_name?: string | null
          professional_title?: string | null
          restock_at?: string | null
          system_x: number
          system_y: number
          system_z: number
          updated_at?: string
        }
        Update: {
          candidate_id?: string | null
          class_code?: string
          created_at?: string
          hiring_cost_credits?: number | null
          level?: number | null
          personal_name?: string | null
          professional_title?: string | null
          restock_at?: string | null
          system_x?: number
          system_y?: number
          system_z?: number
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "recruitment_agency_slots_system_fkey"
            columns: ["system_x", "system_y", "system_z"]
            isOneToOne: false
            referencedRelation: "systems"
            referencedColumns: ["x", "y", "z"]
          },
        ]
      }
      ship_interplanetary_travels: {
        Row: {
          arrives_at: string
          completed_at: string | null
          coordinate: string
          departed_at: string
          direction: string
          distance: number
          food_accounted_until: string
          food_consumed: number
          food_consumption_multiplier: number
          food_consumption_remainder: number
          food_crew_count: number
          fuel_accounted_until: string
          fuel_consumed: number
          fuel_cost: number
          fuel_paused_seconds: number
          fuel_per_distance: number
          fuel_warning_at: string | null
          id: string
          npc_rescue_mission_id: string | null
          orbital_time_unit_seconds: number
          origin_planet: number
          payroll_accounted_until: string
          reference_distance: number
          refueling_started_at: string | null
          refueling_until: string | null
          rescue_mission_id: string | null
          return_of_planetary_trip_id: string | null
          return_of_trip_id: string | null
          ship_id: string
          ship_speed: number
          side: string
          status: string
          system_x: number
          system_y: number
          system_z: number
          tier_percent: number
          water_accounted_until: string
          water_consumed: number
          water_consumption_multiplier: number
        }
        ComputedFields: never
        Insert: {
          arrives_at: string
          completed_at?: string | null
          coordinate: string
          departed_at: string
          direction: string
          distance: number
          food_accounted_until?: string
          food_consumed?: number
          food_consumption_multiplier?: number
          food_consumption_remainder?: number
          food_crew_count?: number
          fuel_accounted_until: string
          fuel_consumed?: number
          fuel_cost: number
          fuel_paused_seconds?: number
          fuel_per_distance: number
          fuel_warning_at?: string | null
          id?: string
          npc_rescue_mission_id?: string | null
          orbital_time_unit_seconds: number
          origin_planet: number
          payroll_accounted_until?: string
          reference_distance: number
          refueling_started_at?: string | null
          refueling_until?: string | null
          rescue_mission_id?: string | null
          return_of_planetary_trip_id?: string | null
          return_of_trip_id?: string | null
          ship_id: string
          ship_speed: number
          side: string
          status?: string
          system_x: number
          system_y: number
          system_z: number
          tier_percent: number
          water_accounted_until?: string
          water_consumed?: number
          water_consumption_multiplier?: number
        }
        Update: {
          arrives_at?: string
          completed_at?: string | null
          coordinate?: string
          departed_at?: string
          direction?: string
          distance?: number
          food_accounted_until?: string
          food_consumed?: number
          food_consumption_multiplier?: number
          food_consumption_remainder?: number
          food_crew_count?: number
          fuel_accounted_until?: string
          fuel_consumed?: number
          fuel_cost?: number
          fuel_paused_seconds?: number
          fuel_per_distance?: number
          fuel_warning_at?: string | null
          id?: string
          npc_rescue_mission_id?: string | null
          orbital_time_unit_seconds?: number
          origin_planet?: number
          payroll_accounted_until?: string
          reference_distance?: number
          refueling_started_at?: string | null
          refueling_until?: string | null
          rescue_mission_id?: string | null
          return_of_planetary_trip_id?: string | null
          return_of_trip_id?: string | null
          ship_id?: string
          ship_speed?: number
          side?: string
          status?: string
          system_x?: number
          system_y?: number
          system_z?: number
          tier_percent?: number
          water_accounted_until?: string
          water_consumed?: number
          water_consumption_multiplier?: number
        }
        Relationships: [
          {
            foreignKeyName: "ship_interplanetary_travels_npc_rescue_mission_id_fkey"
            columns: ["npc_rescue_mission_id"]
            isOneToOne: false
            referencedRelation: "planetary_demand_missions"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "ship_interplanetary_travels_origin_fkey"
            columns: ["system_x", "system_y", "system_z", "origin_planet"]
            isOneToOne: false
            referencedRelation: "planets"
            referencedColumns: [
              "system_x",
              "system_y",
              "system_z",
              "planet_number",
            ]
          },
          {
            foreignKeyName: "ship_interplanetary_travels_rescue_mission_id_fkey"
            columns: ["rescue_mission_id"]
            isOneToOne: false
            referencedRelation: "ship_rescue_missions"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "ship_interplanetary_travels_return_of_planetary_trip_id_fkey"
            columns: ["return_of_planetary_trip_id"]
            isOneToOne: false
            referencedRelation: "ship_planetary_travels"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "ship_interplanetary_travels_return_of_trip_id_fkey"
            columns: ["return_of_trip_id"]
            isOneToOne: false
            referencedRelation: "ship_interplanetary_travels"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "ship_interplanetary_travels_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ship_hull_integrity"
            referencedColumns: ["ship_id"]
          },
          {
            foreignKeyName: "ship_interplanetary_travels_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ships"
            referencedColumns: ["id"]
          },
        ]
      }
      ship_inventory: {
        Row: {
          good_code: string
          quantity: number
          ship_id: string
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          good_code: string
          quantity: number
          ship_id: string
          updated_at?: string
        }
        Update: {
          good_code?: string
          quantity?: number
          ship_id?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "ship_inventory_good_code_fkey"
            columns: ["good_code"]
            isOneToOne: false
            referencedRelation: "goods"
            referencedColumns: ["code"]
          },
          {
            foreignKeyName: "ship_inventory_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ship_hull_integrity"
            referencedColumns: ["ship_id"]
          },
          {
            foreignKeyName: "ship_inventory_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ships"
            referencedColumns: ["id"]
          },
        ]
      }
      ship_mdas_probe_slots: {
        Row: {
          integrated_at: string
          module_id: string
          probe_code: string
          probe_instance_id: string
          slot_number: number
        }
        ComputedFields: never
        Insert: {
          integrated_at?: string
          module_id: string
          probe_code: string
          probe_instance_id: string
          slot_number: number
        }
        Update: {
          integrated_at?: string
          module_id?: string
          probe_code?: string
          probe_instance_id?: string
          slot_number?: number
        }
        Relationships: [
          {
            foreignKeyName: "ship_mdas_probe_slots_module_id_fkey"
            columns: ["module_id"]
            isOneToOne: false
            referencedRelation: "ship_modules"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "ship_mdas_probe_slots_probe_code_fkey"
            columns: ["probe_code"]
            isOneToOne: false
            referencedRelation: "goods"
            referencedColumns: ["code"]
          },
        ]
      }
      ship_module_catalog: {
        Row: {
          accepted_fuel_types: string[]
          cargo_capacity_m3: number
          created_at: string
          crew_capacity: number
          description: string
          family: string
          food_capacity: number
          fuel_capacity: number
          generation: number
          liquid_capacity_l: number
          max_upgrades: number
          module_code: string
          name: string
          packaged_volume_m3: number
          physical_volume_m3: number
          properties: NonNullable<Json>
          reference_price_credits: number
          tier: string
          water_capacity: number
        }
        ComputedFields: never
        Insert: {
          accepted_fuel_types?: string[]
          cargo_capacity_m3?: number
          created_at?: string
          crew_capacity?: number
          description?: string
          family: string
          food_capacity?: number
          fuel_capacity?: number
          generation?: number
          liquid_capacity_l?: number
          max_upgrades?: number
          module_code: string
          name: string
          packaged_volume_m3: number
          physical_volume_m3: number
          properties?: NonNullable<Json>
          reference_price_credits?: number
          tier?: string
          water_capacity?: number
        }
        Update: {
          accepted_fuel_types?: string[]
          cargo_capacity_m3?: number
          created_at?: string
          crew_capacity?: number
          description?: string
          family?: string
          food_capacity?: number
          fuel_capacity?: number
          generation?: number
          liquid_capacity_l?: number
          max_upgrades?: number
          module_code?: string
          name?: string
          packaged_volume_m3?: number
          physical_volume_m3?: number
          properties?: NonNullable<Json>
          reference_price_credits?: number
          tier?: string
          water_capacity?: number
        }
        Relationships: []
      }
      ship_module_inventory: {
        Row: {
          acquisition_price_credits: number | null
          id: string
          module_code: string
          packaged_at: string
          ship_id: string
          upgrade_acquisition_price_credits: number
        }
        ComputedFields: never
        Insert: {
          acquisition_price_credits?: number | null
          id?: string
          module_code: string
          packaged_at?: string
          ship_id: string
          upgrade_acquisition_price_credits?: number
        }
        Update: {
          acquisition_price_credits?: number | null
          id?: string
          module_code?: string
          packaged_at?: string
          ship_id?: string
          upgrade_acquisition_price_credits?: number
        }
        Relationships: [
          {
            foreignKeyName: "ship_module_inventory_module_code_fkey"
            columns: ["module_code"]
            isOneToOne: false
            referencedRelation: "ship_module_catalog"
            referencedColumns: ["module_code"]
          },
          {
            foreignKeyName: "ship_module_inventory_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ship_hull_integrity"
            referencedColumns: ["ship_id"]
          },
          {
            foreignKeyName: "ship_module_inventory_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ships"
            referencedColumns: ["id"]
          },
        ]
      }
      ship_modules: {
        Row: {
          acquisition_price_credits: number | null
          id: string
          installed_at: string
          integrity: number
          module_code: string
          ship_id: string
          upgrade_acquisition_price_credits: number
        }
        ComputedFields: never
        Insert: {
          acquisition_price_credits?: number | null
          id?: string
          installed_at?: string
          integrity?: number
          module_code: string
          ship_id: string
          upgrade_acquisition_price_credits?: number
        }
        Update: {
          acquisition_price_credits?: number | null
          id?: string
          installed_at?: string
          integrity?: number
          module_code?: string
          ship_id?: string
          upgrade_acquisition_price_credits?: number
        }
        Relationships: [
          {
            foreignKeyName: "ship_modules_module_code_fkey"
            columns: ["module_code"]
            isOneToOne: false
            referencedRelation: "ship_module_catalog"
            referencedColumns: ["module_code"]
          },
          {
            foreignKeyName: "ship_modules_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ship_hull_integrity"
            referencedColumns: ["ship_id"]
          },
          {
            foreignKeyName: "ship_modules_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ships"
            referencedColumns: ["id"]
          },
        ]
      }
      ship_planetary_travels: {
        Row: {
          arrives_at: string
          completed_at: string | null
          departed_at: string
          destination_planet: number
          distance: number
          food_accounted_until: string
          food_consumed: number
          food_consumption_multiplier: number
          food_consumption_remainder: number
          food_crew_count: number
          fuel_accounted_until: string
          fuel_consumed: number
          fuel_cost: number
          fuel_paused_seconds: number
          fuel_per_distance: number
          fuel_warning_at: string | null
          id: string
          orbital_time_unit_seconds: number
          origin_planet: number
          origin_was_in_space: boolean
          payroll_accounted_until: string
          refueling_position_x: number | null
          refueling_position_y: number | null
          refueling_progress: number | null
          refueling_reference_planet_number: number | null
          refueling_started_at: string | null
          refueling_until: string | null
          route_end_x: number
          route_end_y: number
          route_start_x: number
          route_start_y: number
          ship_id: string
          ship_speed: number
          status: string
          system_x: number
          system_y: number
          system_z: number
          water_accounted_until: string
          water_consumed: number
          water_consumption_multiplier: number
        }
        ComputedFields: never
        Insert: {
          arrives_at: string
          completed_at?: string | null
          departed_at: string
          destination_planet: number
          distance: number
          food_accounted_until?: string
          food_consumed?: number
          food_consumption_multiplier?: number
          food_consumption_remainder?: number
          food_crew_count?: number
          fuel_accounted_until: string
          fuel_consumed?: number
          fuel_cost: number
          fuel_paused_seconds?: number
          fuel_per_distance?: number
          fuel_warning_at?: string | null
          id?: string
          orbital_time_unit_seconds: number
          origin_planet: number
          origin_was_in_space?: boolean
          payroll_accounted_until?: string
          refueling_position_x?: number | null
          refueling_position_y?: number | null
          refueling_progress?: number | null
          refueling_reference_planet_number?: number | null
          refueling_started_at?: string | null
          refueling_until?: string | null
          route_end_x: number
          route_end_y: number
          route_start_x: number
          route_start_y: number
          ship_id: string
          ship_speed: number
          status?: string
          system_x: number
          system_y: number
          system_z: number
          water_accounted_until?: string
          water_consumed?: number
          water_consumption_multiplier?: number
        }
        Update: {
          arrives_at?: string
          completed_at?: string | null
          departed_at?: string
          destination_planet?: number
          distance?: number
          food_accounted_until?: string
          food_consumed?: number
          food_consumption_multiplier?: number
          food_consumption_remainder?: number
          food_crew_count?: number
          fuel_accounted_until?: string
          fuel_consumed?: number
          fuel_cost?: number
          fuel_paused_seconds?: number
          fuel_per_distance?: number
          fuel_warning_at?: string | null
          id?: string
          orbital_time_unit_seconds?: number
          origin_planet?: number
          origin_was_in_space?: boolean
          payroll_accounted_until?: string
          refueling_position_x?: number | null
          refueling_position_y?: number | null
          refueling_progress?: number | null
          refueling_reference_planet_number?: number | null
          refueling_started_at?: string | null
          refueling_until?: string | null
          route_end_x?: number
          route_end_y?: number
          route_start_x?: number
          route_start_y?: number
          ship_id?: string
          ship_speed?: number
          status?: string
          system_x?: number
          system_y?: number
          system_z?: number
          water_accounted_until?: string
          water_consumed?: number
          water_consumption_multiplier?: number
        }
        Relationships: [
          {
            foreignKeyName: "ship_planetary_travels_destination_fkey"
            columns: ["system_x", "system_y", "system_z", "destination_planet"]
            isOneToOne: false
            referencedRelation: "planets"
            referencedColumns: [
              "system_x",
              "system_y",
              "system_z",
              "planet_number",
            ]
          },
          {
            foreignKeyName: "ship_planetary_travels_origin_fkey"
            columns: ["system_x", "system_y", "system_z", "origin_planet"]
            isOneToOne: false
            referencedRelation: "planets"
            referencedColumns: [
              "system_x",
              "system_y",
              "system_z",
              "planet_number",
            ]
          },
          {
            foreignKeyName: "ship_planetary_travels_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ship_hull_integrity"
            referencedColumns: ["ship_id"]
          },
          {
            foreignKeyName: "ship_planetary_travels_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ships"
            referencedColumns: ["id"]
          },
        ]
      }
      ship_probe_inventory: {
        Row: {
          probe_code: string
          quantity: number
          ship_id: string
          updated_at: string
        }
        ComputedFields: never
        Insert: {
          probe_code: string
          quantity: number
          ship_id: string
          updated_at?: string
        }
        Update: {
          probe_code?: string
          quantity?: number
          ship_id?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "ship_probe_inventory_probe_code_fkey"
            columns: ["probe_code"]
            isOneToOne: false
            referencedRelation: "goods"
            referencedColumns: ["code"]
          },
          {
            foreignKeyName: "ship_probe_inventory_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ship_hull_integrity"
            referencedColumns: ["ship_id"]
          },
          {
            foreignKeyName: "ship_probe_inventory_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ships"
            referencedColumns: ["id"]
          },
        ]
      }
      ship_rescue_mission_acceptances: {
        Row: {
          accepted_at: string
          mission_id: string
          player_id: string
        }
        ComputedFields: never
        Insert: {
          accepted_at?: string
          mission_id: string
          player_id: string
        }
        Update: {
          accepted_at?: string
          mission_id?: string
          player_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "ship_rescue_mission_acceptances_mission_id_fkey"
            columns: ["mission_id"]
            isOneToOne: false
            referencedRelation: "ship_rescue_missions"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "ship_rescue_mission_acceptances_player_id_fkey"
            columns: ["player_id"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
        ]
      }
      ship_rescue_mission_rejections: {
        Row: {
          mission_id: string
          player_id: string
          rejected_at: string
        }
        ComputedFields: never
        Insert: {
          mission_id: string
          player_id: string
          rejected_at?: string
        }
        Update: {
          mission_id?: string
          player_id?: string
          rejected_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "ship_rescue_mission_rejections_mission_id_fkey"
            columns: ["mission_id"]
            isOneToOne: false
            referencedRelation: "ship_rescue_missions"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "ship_rescue_mission_rejections_player_id_fkey"
            columns: ["player_id"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
        ]
      }
      ship_rescue_missions: {
        Row: {
          accepted_at: string | null
          accepted_by_player_id: string | null
          coordinate: string
          drifted_at: string | null
          drifted_planet_number: number | null
          id: string
          interplanetary_travel_id: string | null
          position_x: number | null
          position_y: number | null
          recovered_at: string | null
          reference_planet_number: number
          rescue_return_travel_id: string | null
          rescued_at: string | null
          rescued_by_player_id: string | null
          rescuer_ship_id: string | null
          reward_credits: number
          reward_reserved_credits: number
          ship_id: string
          side: string
          status: string
          stranded_at: string
          stranded_player_id: string
          system_x: number
          system_y: number
          system_z: number
          travel_id: string | null
        }
        ComputedFields: never
        Insert: {
          accepted_at?: string | null
          accepted_by_player_id?: string | null
          coordinate: string
          drifted_at?: string | null
          drifted_planet_number?: number | null
          id?: string
          interplanetary_travel_id?: string | null
          position_x?: number | null
          position_y?: number | null
          recovered_at?: string | null
          reference_planet_number: number
          rescue_return_travel_id?: string | null
          rescued_at?: string | null
          rescued_by_player_id?: string | null
          rescuer_ship_id?: string | null
          reward_credits?: number
          reward_reserved_credits?: number
          ship_id: string
          side: string
          status?: string
          stranded_at: string
          stranded_player_id: string
          system_x: number
          system_y: number
          system_z: number
          travel_id?: string | null
        }
        Update: {
          accepted_at?: string | null
          accepted_by_player_id?: string | null
          coordinate?: string
          drifted_at?: string | null
          drifted_planet_number?: number | null
          id?: string
          interplanetary_travel_id?: string | null
          position_x?: number | null
          position_y?: number | null
          recovered_at?: string | null
          reference_planet_number?: number
          rescue_return_travel_id?: string | null
          rescued_at?: string | null
          rescued_by_player_id?: string | null
          rescuer_ship_id?: string | null
          reward_credits?: number
          reward_reserved_credits?: number
          ship_id?: string
          side?: string
          status?: string
          stranded_at?: string
          stranded_player_id?: string
          system_x?: number
          system_y?: number
          system_z?: number
          travel_id?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "ship_rescue_missions_accepted_by_player_id_fkey"
            columns: ["accepted_by_player_id"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "ship_rescue_missions_drifted_planet_fkey"
            columns: [
              "system_x",
              "system_y",
              "system_z",
              "drifted_planet_number",
            ]
            isOneToOne: false
            referencedRelation: "planets"
            referencedColumns: [
              "system_x",
              "system_y",
              "system_z",
              "planet_number",
            ]
          },
          {
            foreignKeyName: "ship_rescue_missions_interplanetary_travel_id_fkey"
            columns: ["interplanetary_travel_id"]
            isOneToOne: false
            referencedRelation: "ship_interplanetary_travels"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "ship_rescue_missions_reference_planet_fkey"
            columns: [
              "system_x",
              "system_y",
              "system_z",
              "reference_planet_number",
            ]
            isOneToOne: false
            referencedRelation: "planets"
            referencedColumns: [
              "system_x",
              "system_y",
              "system_z",
              "planet_number",
            ]
          },
          {
            foreignKeyName: "ship_rescue_missions_rescue_return_travel_id_fkey"
            columns: ["rescue_return_travel_id"]
            isOneToOne: false
            referencedRelation: "ship_interplanetary_travels"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "ship_rescue_missions_rescued_by_player_id_fkey"
            columns: ["rescued_by_player_id"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "ship_rescue_missions_rescuer_ship_id_fkey"
            columns: ["rescuer_ship_id"]
            isOneToOne: false
            referencedRelation: "ship_hull_integrity"
            referencedColumns: ["ship_id"]
          },
          {
            foreignKeyName: "ship_rescue_missions_rescuer_ship_id_fkey"
            columns: ["rescuer_ship_id"]
            isOneToOne: false
            referencedRelation: "ships"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "ship_rescue_missions_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ship_hull_integrity"
            referencedColumns: ["ship_id"]
          },
          {
            foreignKeyName: "ship_rescue_missions_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ships"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "ship_rescue_missions_stranded_player_id_fkey"
            columns: ["stranded_player_id"]
            isOneToOne: false
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "ship_rescue_missions_travel_id_fkey"
            columns: ["travel_id"]
            isOneToOne: true
            referencedRelation: "ship_planetary_travels"
            referencedColumns: ["id"]
          },
        ]
      }
      ships: {
        Row: {
          cargo_capacity_m3: number
          class: string
          created_at: string
          credits: number
          food: number
          food_legacy: number
          fuel: number
          fuel_type: string | null
          hull_integrity: number
          hull_volume_m3: number
          id: string
          local_zone_coordinate: string | null
          local_zone_planetary_trip_id: string | null
          local_zone_side: string | null
          local_zone_trip_id: string | null
          max_food: number
          max_fuel: number
          max_hull: number
          max_water: number
          mounted_food_good_code: string | null
          mounted_food_items: number
          name: string
          planet_number: number
          player_id: string
          space_x: number | null
          space_y: number | null
          starting_allowance_granted_at: string | null
          water: number
          x: number
          y: number
          z: number
        }
        ComputedFields: never
        Insert: {
          cargo_capacity_m3?: number
          class?: string
          created_at?: string
          credits?: number
          food?: number
          food_legacy?: number
          fuel?: number
          fuel_type?: string | null
          hull_integrity?: number
          hull_volume_m3?: number
          id?: string
          local_zone_coordinate?: string | null
          local_zone_planetary_trip_id?: string | null
          local_zone_side?: string | null
          local_zone_trip_id?: string | null
          max_food?: number
          max_fuel?: number
          max_hull?: number
          max_water?: number
          mounted_food_good_code?: string | null
          mounted_food_items?: number
          name: string
          planet_number?: number
          player_id: string
          space_x?: number | null
          space_y?: number | null
          starting_allowance_granted_at?: string | null
          water?: number
          x?: number
          y?: number
          z?: number
        }
        Update: {
          cargo_capacity_m3?: number
          class?: string
          created_at?: string
          credits?: number
          food?: number
          food_legacy?: number
          fuel?: number
          fuel_type?: string | null
          hull_integrity?: number
          hull_volume_m3?: number
          id?: string
          local_zone_coordinate?: string | null
          local_zone_planetary_trip_id?: string | null
          local_zone_side?: string | null
          local_zone_trip_id?: string | null
          max_food?: number
          max_fuel?: number
          max_hull?: number
          max_water?: number
          mounted_food_good_code?: string | null
          mounted_food_items?: number
          name?: string
          planet_number?: number
          player_id?: string
          space_x?: number | null
          space_y?: number | null
          starting_allowance_granted_at?: string | null
          water?: number
          x?: number
          y?: number
          z?: number
        }
        Relationships: [
          {
            foreignKeyName: "ships_local_zone_planetary_trip_id_fkey"
            columns: ["local_zone_planetary_trip_id"]
            isOneToOne: false
            referencedRelation: "ship_planetary_travels"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "ships_local_zone_trip_fkey"
            columns: ["local_zone_trip_id"]
            isOneToOne: false
            referencedRelation: "ship_interplanetary_travels"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "ships_mounted_food_good_code_fkey"
            columns: ["mounted_food_good_code"]
            isOneToOne: false
            referencedRelation: "goods"
            referencedColumns: ["code"]
          },
          {
            foreignKeyName: "ships_planet_location_fkey"
            columns: ["x", "y", "z", "planet_number"]
            isOneToOne: false
            referencedRelation: "planets"
            referencedColumns: [
              "system_x",
              "system_y",
              "system_z",
              "planet_number",
            ]
          },
          {
            foreignKeyName: "ships_player_id_fkey"
            columns: ["player_id"]
            isOneToOne: true
            referencedRelation: "profiles"
            referencedColumns: ["id"]
          },
        ]
      }
      systems: {
        Row: {
          jump_port_planet: number
          name: string
          orbit_epoch: string
          planet_count: number
          x: number
          y: number
          z: number
        }
        ComputedFields: never
        Insert: {
          jump_port_planet: number
          name: string
          orbit_epoch?: string
          planet_count: number
          x: number
          y: number
          z: number
        }
        Update: {
          jump_port_planet?: number
          name?: string
          orbit_epoch?: string
          planet_count?: number
          x?: number
          y?: number
          z?: number
        }
        Relationships: []
      }
      workshop_transactions: {
        Row: {
          cargo_volume_m3: number
          created_at: string
          good_code: string
          id: string
          planet_number: number
          quantity: number
          ship_id: string
          system_x: number
          system_y: number
          system_z: number
          total_credits: number
          unit_price_credits: number
        }
        ComputedFields: never
        Insert: {
          cargo_volume_m3: number
          created_at?: string
          good_code: string
          id?: string
          planet_number: number
          quantity: number
          ship_id: string
          system_x: number
          system_y: number
          system_z: number
          total_credits: number
          unit_price_credits: number
        }
        Update: {
          cargo_volume_m3?: number
          created_at?: string
          good_code?: string
          id?: string
          planet_number?: number
          quantity?: number
          ship_id?: string
          system_x?: number
          system_y?: number
          system_z?: number
          total_credits?: number
          unit_price_credits?: number
        }
        Relationships: [
          {
            foreignKeyName: "workshop_transactions_good_code_fkey"
            columns: ["good_code"]
            isOneToOne: false
            referencedRelation: "goods"
            referencedColumns: ["code"]
          },
          {
            foreignKeyName: "workshop_transactions_planet_fkey"
            columns: ["system_x", "system_y", "system_z", "planet_number"]
            isOneToOne: false
            referencedRelation: "planets"
            referencedColumns: [
              "system_x",
              "system_y",
              "system_z",
              "planet_number",
            ]
          },
          {
            foreignKeyName: "workshop_transactions_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ship_hull_integrity"
            referencedColumns: ["ship_id"]
          },
          {
            foreignKeyName: "workshop_transactions_ship_id_fkey"
            columns: ["ship_id"]
            isOneToOne: false
            referencedRelation: "ships"
            referencedColumns: ["id"]
          },
        ]
      }
    }
    Views: {
      ship_hull_integrity: {
        Row: {
          hull_integrity: number | null
          installed_module_count: number | null
          ship_id: string | null
        }
        ComputedFields: never
        Relationships: []
      }
    }
    Functions: {
      accept_planetary_demand_mission: {
        Args: { p_mission_id: string }
        Returns: Json
      }
      accept_planetary_npc_rescue_mission: {
        Args: { p_mission_id: string }
        Returns: Json
      }
      accept_ship_rescue_mission: {
        Args: { p_mission_id: string }
        Returns: Json
      }
      assign_crew_member: {
        Args: { p_assign_to_ship: boolean; p_crew_member_id: string }
        Returns: Json
      }
      buy_market_good: {
        Args: { p_good_code: string; p_quantity: number }
        Returns: Json
      }
      buy_ship_module: { Args: { p_module_code: string }; Returns: Json }
      buy_workshop_good: {
        Args: { p_good_code: string; p_quantity: number }
        Returns: Json
      }
      cancel_interstellar_carrier_reservation: {
        Args: { p_reservation_id: string }
        Returns: {
          arrival_x: number
          arrival_y: number
          arrival_z: number
          boarded_at: string | null
          boarding_source: string
          cancelled_at: string | null
          carrier_id: string
          completed_at: string | null
          cycle_started_at: string
          departed_at: string | null
          departure_port_side: string
          departure_x: number
          departure_y: number
          departure_z: number
          disembarked_at: string | null
          expired_at: string | null
          id: string
          player_id: string
          refunded_credits: number
          reservation_expires_at: string
          reserved_at: string
          ship_id: string
          status: string
          ticket_fare_credits: number
        }
        SetofOptions: {
          from: "*"
          to: "interstellar_carrier_reservations"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      cancel_interstellar_carrier_walkup_queue: {
        Args: { p_queue_entry_id: string }
        Returns: {
          boarded_at: string | null
          carrier_id: string
          closed_at: string | null
          cycle_started_at: string
          departure_port_side: string
          failure_code: string | null
          id: string
          player_id: string
          queue_number: number
          queued_at: string
          reservation_id: string | null
          ship_id: string
          status: string
        }
        SetofOptions: {
          from: "*"
          to: "interstellar_carrier_walkup_queue"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      cancel_p2p_market_order: { Args: { p_order_id: string }; Returns: Json }
      cancel_planetary_demand_mission: {
        Args: { p_mission_id: string }
        Returns: Json
      }
      create_p2p_market_order: {
        Args: {
          p_good_code: string
          p_limit_price_credits: number
          p_quantity: number
          p_request_id: string
          p_side: string
        }
        Returns: Json
      }
      create_ship: {
        Args: { p_ship_name: string }
        Returns: {
          cargo_capacity_m3: number
          class: string
          created_at: string
          credits: number
          food: number
          food_legacy: number
          fuel: number
          fuel_type: string | null
          hull_integrity: number
          hull_volume_m3: number
          id: string
          local_zone_coordinate: string | null
          local_zone_planetary_trip_id: string | null
          local_zone_side: string | null
          local_zone_trip_id: string | null
          max_food: number
          max_fuel: number
          max_hull: number
          max_water: number
          mounted_food_good_code: string | null
          mounted_food_items: number
          name: string
          planet_number: number
          player_id: string
          space_x: number | null
          space_y: number | null
          starting_allowance_granted_at: string | null
          water: number
          x: number
          y: number
          z: number
        }
        SetofOptions: {
          from: "*"
          to: "ships"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      deploy_probe: {
        Args: { p_cycles: number; p_probe_instance_id: string }
        Returns: Json
      }
      deposit_bank_credits: { Args: { p_amount: number }; Returns: Json }
      discard_probe_contents: {
        Args: { p_probe_instance_id: string }
        Returns: Json
      }
      disembark_interstellar_carrier: {
        Args: { p_reservation_id: string }
        Returns: {
          arrival_x: number
          arrival_y: number
          arrival_z: number
          boarded_at: string | null
          boarding_source: string
          cancelled_at: string | null
          carrier_id: string
          completed_at: string | null
          cycle_started_at: string
          departed_at: string | null
          departure_port_side: string
          departure_x: number
          departure_y: number
          departure_z: number
          disembarked_at: string | null
          expired_at: string | null
          id: string
          player_id: string
          refunded_credits: number
          reservation_expires_at: string
          reserved_at: string
          ship_id: string
          status: string
          ticket_fare_credits: number
        }
        SetofOptions: {
          from: "*"
          to: "interstellar_carrier_reservations"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      dock_planetary_npc_rescue_mission: {
        Args: { p_mission_id: string }
        Returns: Json
      }
      dock_rescue_mission: {
        Args: { p_mission_id: string; p_source: string }
        Returns: Json
      }
      dock_ship_rescue_mission: {
        Args: { p_mission_id: string }
        Returns: Json
      }
      cancel_ship_fabrication: { Args: { p_job_id: string }; Returns: Json }
      fabricate_ship_good: {
        Args: { p_quantity: number; p_recipe_code: string }
        Returns: Json
      }
      get_bank_financial_overview: { Args: { p_days?: number }; Returns: Json }
      get_bank_overview: { Args: Record<PropertyKey, never>; Returns: Json }
      get_crew_research: { Args: Record<PropertyKey, never>; Returns: Json }
      get_crew_salary_debts: { Args: Record<PropertyKey, never>; Returns: Json }
      get_interstellar_carrier_agency: {
        Args: Record<PropertyKey, never>
        Returns: {
          availability_is_next_cycle: boolean
          available_seats: number
          carrier_id: string
          current_port_side: string
          destination_port_planet_name: string
          destination_system_name: string
          destination_x: number
          destination_y: number
          destination_z: number
          fare_credits: number
          is_current_port: boolean
          next_departure_at: string
          origin_port_planet_name: string
          passenger_count: number
          phase: string
          phase_started_at: string
          phase_system_name: string
          reservation_closes_at: string
          seat_capacity: number
        }[]
      }
      get_interstellar_carrier_manifest: {
        Args: Record<PropertyKey, never>
        Returns: {
          seat_number: number
          ship_class: string
          ship_name: string
        }[]
      }
      get_interstellar_carrier_walkup_queue_position: {
        Args: { p_carrier_id: string }
        Returns: {
          queue_entry_id: string
          queue_position: number
          queued_at: string
          status: string
        }[]
      }
      get_p2p_market: { Args: Record<PropertyKey, never>; Returns: Json }
      get_planet_market: { Args: Record<PropertyKey, never>; Returns: Json }
      get_planet_workshop: { Args: Record<PropertyKey, never>; Returns: Json }
      get_planetary_demand_board: {
        Args: Record<PropertyKey, never>
        Returns: Json
      }
      get_recruitment_agency: {
        Args: Record<PropertyKey, never>
        Returns: Json
      }
      get_server_time: { Args: Record<PropertyKey, never>; Returns: string }
      get_ship_fabrication: { Args: Record<PropertyKey, never>; Returns: Json }
      get_ship_fabrication_pause_state: {
        Args: Record<PropertyKey, never>
        Returns: Json
      }
      get_ship_loadout: { Args: Record<PropertyKey, never>; Returns: Json }
      get_ship_loadout_base: { Args: Record<PropertyKey, never>; Returns: Json }
      get_ship_module_removal_availability: {
        Args: Record<PropertyKey, never>
        Returns: Json
      }
      get_ship_probe_status: { Args: Record<PropertyKey, never>; Returns: Json }
      get_ship_rescue_missions_board: {
        Args: Record<PropertyKey, never>
        Returns: Json
      }
      hire_recruitment_candidate: {
        Args: { p_candidate_id: string }
        Returns: Json
      }
      install_ship_module: { Args: { p_module_id: string }; Returns: Json }
      install_ship_module_upgrade: {
        Args: { p_module_id: string; p_upgrade_code: string }
        Returns: Json
      }
      integrate_probe_to_mdas: {
        Args: { p_probe_code: string; p_quantity?: number }
        Returns: Json
      }
      integrate_stored_probe_to_mdas: {
        Args: { p_probe_instance_id: string }
        Returns: Json
      }
      join_interstellar_carrier_walkup_queue: {
        Args: { p_carrier_id: string }
        Returns: {
          boarded_at: string | null
          carrier_id: string
          closed_at: string | null
          cycle_started_at: string
          departure_port_side: string
          failure_code: string | null
          id: string
          player_id: string
          queue_number: number
          queued_at: string
          reservation_id: string | null
          ship_id: string
          status: string
        }
        SetofOptions: {
          from: "*"
          to: "interstellar_carrier_walkup_queue"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      mount_ship_food: { Args: { p_good_code: string }; Returns: Json }
      pause_ship_fabrication:
        | { Args: Record<PropertyKey, never>; Returns: Json }
        | { Args: { p_job_id: string }; Returns: Json }
      promote_crew_member: { Args: { p_crew_member_id: string }; Returns: Json }
      reject_ship_rescue_mission: {
        Args: { p_mission_id: string }
        Returns: Json
      }
      reload_ship_food: { Args: Record<PropertyKey, never>; Returns: Json }
      remove_ship_module: { Args: { p_module_id: string }; Returns: Json }
      repay_bank_loan: {
        Args: { p_amount: number; p_loan_id: string }
        Returns: Json
      }
      request_bank_loan: { Args: { p_amount: number }; Returns: Json }
      reserve_interstellar_carrier: {
        Args: { p_carrier_id: string }
        Returns: {
          arrival_x: number
          arrival_y: number
          arrival_z: number
          boarded_at: string | null
          boarding_source: string
          cancelled_at: string | null
          carrier_id: string
          completed_at: string | null
          cycle_started_at: string
          departed_at: string | null
          departure_port_side: string
          departure_x: number
          departure_y: number
          departure_z: number
          disembarked_at: string | null
          expired_at: string | null
          id: string
          player_id: string
          refunded_credits: number
          reservation_expires_at: string
          reserved_at: string
          ship_id: string
          status: string
          ticket_fare_credits: number
        }
        SetofOptions: {
          from: "*"
          to: "interstellar_carrier_reservations"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      resolve_planetary_travel: {
        Args: Record<PropertyKey, never>
        Returns: number
      }
      resume_ship_fabrication:
        | { Args: Record<PropertyKey, never>; Returns: Json }
        | { Args: { p_job_id: string }; Returns: Json }
      retrieve_probe: { Args: { p_probe_instance_id: string }; Returns: Json }
      sell_market_good: {
        Args: { p_good_code: string; p_quantity: number }
        Returns: Json
      }
      sell_workshop_good: {
        Args: { p_good_code: string; p_quantity: number }
        Returns: Json
      }
      settle_crew_member_salary: {
        Args: { p_crew_member_id: string }
        Returns: Json
      }
      scan_rescue_mission: {
        Args: { p_mission_id: string; p_source: string }
        Returns: Json
      }
      settle_crew_payroll: { Args: Record<PropertyKey, never>; Returns: Json }
      start_crew_research_node: {
        Args: { p_crew_member_id: string; p_node_index: number; p_rank: number }
        Returns: Json
      }
      start_interplanetary_return: {
        Args: Record<PropertyKey, never>
        Returns: {
          arrives_at: string
          completed_at: string | null
          coordinate: string
          departed_at: string
          direction: string
          distance: number
          food_accounted_until: string
          food_consumed: number
          food_consumption_multiplier: number
          food_consumption_remainder: number
          food_crew_count: number
          fuel_accounted_until: string
          fuel_consumed: number
          fuel_cost: number
          fuel_paused_seconds: number
          fuel_per_distance: number
          fuel_warning_at: string | null
          id: string
          npc_rescue_mission_id: string | null
          orbital_time_unit_seconds: number
          origin_planet: number
          payroll_accounted_until: string
          reference_distance: number
          refueling_started_at: string | null
          refueling_until: string | null
          rescue_mission_id: string | null
          return_of_planetary_trip_id: string | null
          return_of_trip_id: string | null
          ship_id: string
          ship_speed: number
          side: string
          status: string
          system_x: number
          system_y: number
          system_z: number
          tier_percent: number
          water_accounted_until: string
          water_consumed: number
          water_consumption_multiplier: number
        }
        SetofOptions: {
          from: "*"
          to: "ship_interplanetary_travels"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      start_interplanetary_travel: {
        Args: { p_coordinate: string }
        Returns: {
          arrives_at: string
          completed_at: string | null
          coordinate: string
          departed_at: string
          direction: string
          distance: number
          food_accounted_until: string
          food_consumed: number
          food_consumption_multiplier: number
          food_consumption_remainder: number
          food_crew_count: number
          fuel_accounted_until: string
          fuel_consumed: number
          fuel_cost: number
          fuel_paused_seconds: number
          fuel_per_distance: number
          fuel_warning_at: string | null
          id: string
          npc_rescue_mission_id: string | null
          orbital_time_unit_seconds: number
          origin_planet: number
          payroll_accounted_until: string
          reference_distance: number
          refueling_started_at: string | null
          refueling_until: string | null
          rescue_mission_id: string | null
          return_of_planetary_trip_id: string | null
          return_of_trip_id: string | null
          ship_id: string
          ship_speed: number
          side: string
          status: string
          system_x: number
          system_y: number
          system_z: number
          tier_percent: number
          water_accounted_until: string
          water_consumed: number
          water_consumption_multiplier: number
        }
        SetofOptions: {
          from: "*"
          to: "ship_interplanetary_travels"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      start_planetary_npc_rescue_return: {
        Args: { p_mission_id: string }
        Returns: {
          arrives_at: string
          completed_at: string | null
          coordinate: string
          departed_at: string
          direction: string
          distance: number
          food_accounted_until: string
          food_consumed: number
          food_consumption_multiplier: number
          food_consumption_remainder: number
          food_crew_count: number
          fuel_accounted_until: string
          fuel_consumed: number
          fuel_cost: number
          fuel_paused_seconds: number
          fuel_per_distance: number
          fuel_warning_at: string | null
          id: string
          npc_rescue_mission_id: string | null
          orbital_time_unit_seconds: number
          origin_planet: number
          payroll_accounted_until: string
          reference_distance: number
          refueling_started_at: string | null
          refueling_until: string | null
          rescue_mission_id: string | null
          return_of_planetary_trip_id: string | null
          return_of_trip_id: string | null
          ship_id: string
          ship_speed: number
          side: string
          status: string
          system_x: number
          system_y: number
          system_z: number
          tier_percent: number
          water_accounted_until: string
          water_consumed: number
          water_consumption_multiplier: number
        }
        SetofOptions: {
          from: "*"
          to: "ship_interplanetary_travels"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      start_planetary_travel: {
        Args: { p_destination_planet: number }
        Returns: {
          arrives_at: string
          completed_at: string | null
          departed_at: string
          destination_planet: number
          distance: number
          food_accounted_until: string
          food_consumed: number
          food_consumption_multiplier: number
          food_consumption_remainder: number
          food_crew_count: number
          fuel_accounted_until: string
          fuel_consumed: number
          fuel_cost: number
          fuel_paused_seconds: number
          fuel_per_distance: number
          fuel_warning_at: string | null
          id: string
          orbital_time_unit_seconds: number
          origin_planet: number
          origin_was_in_space: boolean
          payroll_accounted_until: string
          refueling_position_x: number | null
          refueling_position_y: number | null
          refueling_progress: number | null
          refueling_reference_planet_number: number | null
          refueling_started_at: string | null
          refueling_until: string | null
          route_end_x: number
          route_end_y: number
          route_start_x: number
          route_start_y: number
          ship_id: string
          ship_speed: number
          status: string
          system_x: number
          system_y: number
          system_z: number
          water_accounted_until: string
          water_consumed: number
          water_consumption_multiplier: number
        }
        SetofOptions: {
          from: "*"
          to: "ship_planetary_travels"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      start_rescue_mission_return: {
        Args: { p_mission_id: string; p_source: string }
        Returns: {
          arrives_at: string
          completed_at: string | null
          coordinate: string
          departed_at: string
          direction: string
          distance: number
          food_accounted_until: string
          food_consumed: number
          food_consumption_multiplier: number
          food_consumption_remainder: number
          food_crew_count: number
          fuel_accounted_until: string
          fuel_consumed: number
          fuel_cost: number
          fuel_paused_seconds: number
          fuel_per_distance: number
          fuel_warning_at: string | null
          id: string
          npc_rescue_mission_id: string | null
          orbital_time_unit_seconds: number
          origin_planet: number
          payroll_accounted_until: string
          reference_distance: number
          refueling_started_at: string | null
          refueling_until: string | null
          rescue_mission_id: string | null
          return_of_planetary_trip_id: string | null
          return_of_trip_id: string | null
          ship_id: string
          ship_speed: number
          side: string
          status: string
          system_x: number
          system_y: number
          system_z: number
          tier_percent: number
          water_accounted_until: string
          water_consumed: number
          water_consumption_multiplier: number
        }
        SetofOptions: {
          from: "*"
          to: "ship_interplanetary_travels"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      start_planetary_travel: {
        Args: { p_destination_planet: number }
        Returns: {
          arrives_at: string
          completed_at: string | null
          departed_at: string
          destination_planet: number
          distance: number
          food_accounted_until: string
          food_consumed: number
          food_consumption_multiplier: number
          food_consumption_remainder: number
          food_crew_count: number
          fuel_accounted_until: string
          fuel_consumed: number
          fuel_cost: number
          fuel_paused_seconds: number
          fuel_per_distance: number
          fuel_warning_at: string | null
          id: string
          orbital_time_unit_seconds: number
          origin_planet: number
          origin_was_in_space: boolean
          payroll_accounted_until: string
          refueling_position_x: number | null
          refueling_position_y: number | null
          refueling_progress: number | null
          refueling_reference_planet_number: number | null
          refueling_started_at: string | null
          refueling_until: string | null
          route_end_x: number
          route_end_y: number
          route_start_x: number
          route_start_y: number
          ship_id: string
          ship_speed: number
          status: string
          system_x: number
          system_y: number
          system_z: number
          water_accounted_until: string
          water_consumed: number
          water_consumption_multiplier: number
        }
        SetofOptions: {
          from: "*"
          to: "ship_planetary_travels"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      start_ship_rescue_return: {
        Args: { p_mission_id: string }
        Returns: {
          arrives_at: string
          completed_at: string | null
          coordinate: string
          departed_at: string
          direction: string
          distance: number
          food_accounted_until: string
          food_consumed: number
          food_consumption_multiplier: number
          food_consumption_remainder: number
          food_crew_count: number
          fuel_accounted_until: string
          fuel_consumed: number
          fuel_cost: number
          fuel_paused_seconds: number
          fuel_per_distance: number
          fuel_warning_at: string | null
          id: string
          npc_rescue_mission_id: string | null
          orbital_time_unit_seconds: number
          origin_planet: number
          payroll_accounted_until: string
          reference_distance: number
          refueling_started_at: string | null
          refueling_until: string | null
          rescue_mission_id: string | null
          return_of_planetary_trip_id: string | null
          return_of_trip_id: string | null
          ship_id: string
          ship_speed: number
          side: string
          status: string
          system_x: number
          system_y: number
          system_z: number
          tier_percent: number
          water_accounted_until: string
          water_consumed: number
          water_consumption_multiplier: number
        }
        SetofOptions: {
          from: "*"
          to: "ship_interplanetary_travels"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      stop_planetary_travel: {
        Args: Record<PropertyKey, never>
        Returns: {
          arrives_at: string
          completed_at: string | null
          departed_at: string
          destination_planet: number
          distance: number
          food_accounted_until: string
          food_consumed: number
          food_consumption_multiplier: number
          food_consumption_remainder: number
          food_crew_count: number
          fuel_accounted_until: string
          fuel_consumed: number
          fuel_cost: number
          fuel_paused_seconds: number
          fuel_per_distance: number
          fuel_warning_at: string | null
          id: string
          orbital_time_unit_seconds: number
          origin_planet: number
          origin_was_in_space: boolean
          payroll_accounted_until: string
          refueling_position_x: number | null
          refueling_position_y: number | null
          refueling_progress: number | null
          refueling_reference_planet_number: number | null
          refueling_started_at: string | null
          refueling_until: string | null
          route_end_x: number
          route_end_y: number
          route_start_x: number
          route_start_y: number
          ship_id: string
          ship_speed: number
          status: string
          system_x: number
          system_y: number
          system_z: number
          water_accounted_until: string
          water_consumed: number
          water_consumption_multiplier: number
        }
        SetofOptions: {
          from: "*"
          to: "ship_planetary_travels"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      store_ship_liquid_tank: {
        Args: { p_good_code: string; p_module_id: string; p_quantity: number }
        Returns: Json
      }
      transfer_liquid_tank_to_engine: {
        Args: { p_module_id: string; p_quantity: number }
        Returns: Json
      }
      transfer_liquid_tank_to_water: {
        Args: { p_module_id: string; p_quantity: number }
        Returns: Json
      }
      uninstall_probe_from_mdas: {
        Args: { p_probe_instance_id: string }
        Returns: Json
      }
      unload_probe: { Args: { p_probe_instance_id: string }; Returns: Json }
      unmount_ship_food: { Args: Record<PropertyKey, never>; Returns: Json }
      unpack_ship_food: {
        Args: { p_good_code: string; p_quantity: number }
        Returns: Json
      }
      unpack_ship_fuel: {
        Args: { p_good_code: string; p_quantity: number }
        Returns: Json
      }
      unpack_ship_water: {
        Args: { p_good_code: string; p_quantity: number }
        Returns: Json
      }
      withdraw_bank_deposit: {
        Args: { p_amount: number; p_deposit_id: string }
        Returns: Json
      }
    }
    Enums: {
      [_ in never]: never
    }
    CompositeTypes: {
      [_ in never]: never
    }
  }
}

type DatabaseWithoutInternals = Omit<Database, "__InternalSupabase">

type DefaultSchema = DatabaseWithoutInternals[Extract<keyof Database, "public">]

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
    | keyof DefaultSchema["Tables"]
    | { schema: keyof DatabaseWithoutInternals },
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
    | keyof DefaultSchema["Tables"]
    | { schema: keyof DatabaseWithoutInternals },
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
    | keyof DefaultSchema["Enums"]
    | { schema: keyof DatabaseWithoutInternals },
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
  public: {
    Enums: {},
  },
} as const

export type Planet = Tables<"planets">;
export type Ship = Tables<"ships">;
export type System = Tables<"systems">;
export type InterstellarCarrier = Tables<"interstellar_carriers">;
export type InterstellarCarrierReservation = Tables<"interstellar_carrier_reservations">;
export type InterstellarCarrierWalkupQueue = Tables<"interstellar_carrier_walkup_queue">;
export type InterstellarCarrierPhase = "loading" | "last_call" | "in_transit";
export type InterstellarCarrierPortSide = "a" | "b";
export type InterstellarCarrierReservationStatus =
  | "reserved" | "cancelled" | "expired" | "boarded" | "in_transit" | "disembarked" | "completed";
export type InterstellarCarrierWalkupQueueStatus =
  | "waiting" | "boarded" | "cancelled" | "missed" | "rejected";
export type InterstellarCarrierBoardingSource = "reservation" | "walkup";
