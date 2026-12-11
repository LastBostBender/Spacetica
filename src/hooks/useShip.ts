import { useCallback, useEffect, useRef, useState } from "react";
import { supabase } from "../lib/supabase";
import { useAuth } from "./useAuth";
import type { Ship, System } from "../types/database";

export function useShip() {
  const { user } = useAuth();
  const userId = user?.id ?? null;
  const [ship, setShip] = useState<Ship | null>(null);
  const [system, setSystem] = useState<System | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [reloadVersion, setReloadVersion] = useState(0);
  const hasLoadedOnce = useRef(false);
  const systemCache = useRef<System | null>(null);

  const refresh = useCallback(() => {
    setReloadVersion((version) => version + 1);
  }, []);

  useEffect(() => {
    let active = true;

    async function loadShip() {
      if (!userId) {
        setShip(null);
        setSystem(null);
        systemCache.current = null;
        setError(null);
        setLoading(false);
        hasLoadedOnce.current = true;
        return;
      }

      if (!hasLoadedOnce.current) setLoading(true);

      const { data: shipData, error: shipError } = await supabase
        .from("ships")
        .select("*")
        .eq("player_id", userId)
        .maybeSingle();

      if (!active) return;

      if (shipError) {
        setShip(null);
        setSystem(null);
        systemCache.current = null;
        setError(shipError.message);
        setLoading(false);
        hasLoadedOnce.current = true;
        return;
      }

      if (!shipData) {
        setShip(null);
        setSystem(null);
        systemCache.current = null;
        setError(null);
        setLoading(false);
        hasLoadedOnce.current = true;
        return;
      }

      const cachedSystem = systemCache.current;
      if (
        cachedSystem
        && cachedSystem.x === shipData.x
        && cachedSystem.y === shipData.y
        && cachedSystem.z === shipData.z
      ) {
        setShip(shipData);
        setSystem(cachedSystem);
        setError(null);
        setLoading(false);
        hasLoadedOnce.current = true;
        return;
      }

      const { data: systemData, error: systemError } = await supabase
        .from("systems")
        .select("*")
        .eq("x", shipData.x)
        .eq("y", shipData.y)
        .eq("z", shipData.z)
        .maybeSingle();

      if (!active) return;

      if (systemError || !systemData) {
        setShip(null);
        setSystem(null);
        systemCache.current = null;
        setError(systemError?.message ?? "No se encontró el sistema de la ubicación actual.");
      } else {
        setShip(shipData);
        setSystem(systemData);
        systemCache.current = systemData;
        setError(null);
      }

      setLoading(false);
      hasLoadedOnce.current = true;
    }

    void loadShip();
    return () => { active = false; };
  }, [userId, reloadVersion]);

  return { ship, system, loading, error, refresh };
}
