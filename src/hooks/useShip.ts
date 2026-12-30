import { useCallback, useEffect, useRef, useState } from "react";
import { supabase } from "../lib/supabase";
import { useAuth } from "./useAuth";
import type { Ship, System } from "../types/database";

function transientReadFailure(error: unknown): boolean {
  if (!error || typeof error !== "object") return false;
  const shape = error as { message?: string; status?: number; statusCode?: number };
  const status = shape.status ?? shape.statusCode;
  const message = (shape.message ?? "").toLowerCase();
  return (
    status === 429 ||
    (status !== undefined && status >= 500) ||
    /failed to fetch|networkerror|fetch failed|load failed|timed out|timeout/.test(message)
  );
}

export function useShip() {
  const { user, authRevision } = useAuth();
  const userId = user?.id ?? null;
  const [ship, setShip] = useState<Ship | null>(null);
  const [system, setSystem] = useState<System | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [reloadVersion, setReloadVersion] = useState(0);
  const hasLoadedOnce = useRef(false);
  const hasUsableShip = useRef(false);
  const retryDelayMs = useRef(2_000);
  const systemCache = useRef<System | null>(null);

  const refresh = useCallback(() => {
    setReloadVersion((version) => version + 1);
  }, []);

  useEffect(() => {
    let active = true;
    let retryTimer: number | undefined;

    function scheduleRetry() {
      if (!active || retryTimer !== undefined) return;
      const delay = retryDelayMs.current;
      retryDelayMs.current = Math.min(delay * 2, 30_000);
      retryTimer = window.setTimeout(() => {
        retryTimer = undefined;
        if (active) refresh();
      }, delay);
    }

    function applyReadError(errorMessage: string, error: unknown) {
      if (!active) return;
      setError(hasUsableShip.current && transientReadFailure(error) ? null : errorMessage);
      setLoading(false);
      hasLoadedOnce.current = true;
      if (transientReadFailure(error)) scheduleRetry();
    }

    async function loadShip() {
      if (!userId) {
        setShip(null);
        setSystem(null);
        systemCache.current = null;
        setError(null);
        setLoading(false);
        hasLoadedOnce.current = true;
        hasUsableShip.current = false;
        return;
      }

      if (!hasLoadedOnce.current) setLoading(true);

      try {
        const { data: shipData, error: shipError } = await supabase
          .from("ships")
          .select("*")
          .eq("player_id", userId)
          .maybeSingle();

        if (!active) return;

        if (shipError) {
          applyReadError(shipError.message, shipError);
          return;
        }

        if (!shipData) {
          setShip(null);
          setSystem(null);
          systemCache.current = null;
          hasUsableShip.current = false;
          setError(null);
          setLoading(false);
          hasLoadedOnce.current = true;
          retryDelayMs.current = 2_000;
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
          hasUsableShip.current = true;
          setError(null);
          setLoading(false);
          hasLoadedOnce.current = true;
          retryDelayMs.current = 2_000;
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

        if (systemError) {
          applyReadError(systemError.message, systemError);
          return;
        }

        if (!systemData) {
          hasUsableShip.current = false;
          applyReadError("No se encontró el sistema de la ubicación actual.", null);
          return;
        }

        setShip(shipData);
        setSystem(systemData);
        systemCache.current = systemData;
        hasUsableShip.current = true;
        setError(null);
        setLoading(false);
        hasLoadedOnce.current = true;
        retryDelayMs.current = 2_000;
      } catch (loadError) {
        const message = loadError instanceof Error
          ? loadError.message
          : "No se pudo sincronizar la ubicación de la nave.";
        applyReadError(message, loadError);
      }
    }

    void loadShip();
    return () => {
      active = false;
      if (retryTimer !== undefined) window.clearTimeout(retryTimer);
    };
  }, [userId, reloadVersion, authRevision, refresh]);

  return { ship, system, loading, error, refresh };
}
