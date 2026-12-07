import { useEffect, useState } from "react";
import { supabase } from "../lib/supabase";
import { useAuth } from "./useAuth";
import type { Ship, System } from "../types/database";

export function useShip() {
  const { user } = useAuth();
  const [ship, setShip] = useState<Ship | null>(null);
  const [system, setSystem] = useState<System | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let active = true;

    async function loadShip() {
      if (!user) {
        setShip(null);
        setSystem(null);
        setError(null);
        setLoading(false);
        return;
      }

      setLoading(true);
      const { data: shipData, error: shipError } = await supabase
        .from("ships")
        .select("*")
        .eq("player_id", user.id)
        .maybeSingle();

      if (!active) return;

      if (shipError) {
        setShip(null);
        setSystem(null);
        setError(shipError.message);
        setLoading(false);
        return;
      }

      if (!shipData) {
        setShip(null);
        setSystem(null);
        setError(null);
        setLoading(false);
        return;
      }

      const { data: systemData, error: systemError } = await supabase
        .from("systems")
        .select("*")
        .eq("x", shipData.system_x)
        .eq("y", shipData.system_y)
        .eq("z", shipData.system_z)
        .maybeSingle();

      if (!active) return;

      if (systemError || !systemData) {
        setShip(null);
        setSystem(null);
        setError(systemError?.message ?? "No se encontró el sistema de la ubicación actual.");
      } else {
        setShip(shipData);
        setSystem(systemData);
        setError(null);
      }

      setLoading(false);
    }

    void loadShip();
    return () => { active = false; };
  }, [user]);

  return { ship, system, loading, error };
}
