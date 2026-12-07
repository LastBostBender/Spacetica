export type Faction = "fundadores" | "chicxulub";

export type Profile = {
  id: string;
  username: string | null;
  faction: Faction;
  created_at: string;
};

export type Ship = {
  id: string;
  player_id: string;
  name: string;
  class: "cangrejo";
  hull_integrity: number;
  max_hull: number;
  fuel: number;
  max_fuel: number;
  credits: number;
  created_at: string;
};

export type Database = {
  public: {
    Tables: {
      profiles: {
        Row: Profile;
        Insert: { id: string; username?: string | null; faction?: Faction; created_at?: string };
        Update: { id?: string; username?: string | null; faction?: Faction; created_at?: string };
        Relationships: [];
      };
      ships: {
        Row: Ship;
        Insert: {
          id?: string;
          player_id: string;
          name: string;
          class?: "cangrejo";
          hull_integrity?: number;
          max_hull?: number;
          fuel?: number;
          max_fuel?: number;
          credits?: number;
          created_at?: string;
        };
        Update: {
          id?: string;
          player_id?: string;
          name?: string;
          class?: "cangrejo";
          hull_integrity?: number;
          max_hull?: number;
          fuel?: number;
          max_fuel?: number;
          credits?: number;
          created_at?: string;
        };
        Relationships: [{
          foreignKeyName: "ships_player_id_fkey";
          columns: ["player_id"];
          isOneToOne: true;
          referencedRelation: "profiles";
          referencedColumns: ["id"];
        }];
      };
    };
    Views: Record<string, never>;
    Functions: {
      create_ship: {
        Args: { p_ship_name: string };
        Returns: Ship;
      };
    };
    Enums: Record<string, never>;
    CompositeTypes: Record<string, never>;
  };
};
