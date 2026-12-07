import { useEffect, useState } from "react";
import { supabase } from "../lib/supabase";
import { useAuth } from "./useAuth";
import type { Ship } from "../types/database";

export function useShip() {
  const { user } = useAuth();
  const [ship, setShip] = useState<Ship | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let active = true;

    async function loadShip() {
      if (!user) {
        setShip(null);
        setError(null);
        setLoading(false);
        return;
      }

      setLoading(true);
      const { data, error: queryError } = await supabase
        .from("ships")
        .select("*")
        .eq("player_id", user.id)
        .maybeSingle();

      if (!active) return;

      if (queryError) {
        setError(queryError.message);
        setShip(null);
      } else {
        setError(null);
        setShip(data);
      }
      setLoading(false);
    }

    void loadShip();
    return () => { active = false; };
  }, [user]);

  return { ship, loading, error };
}
