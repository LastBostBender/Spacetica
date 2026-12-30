import { useCallback, useEffect, useRef, useState } from "react";
import { supabase } from "../lib/supabase";

type ServerClockAnchor = {
  serverTimeMs: number;
  monotonicTimeMs: number;
};

/**
 * Exposes server time as an epoch timestamp.
 * The value advances with performance.now(), never with the device wall clock.
 * It resynchronizes after visibility/network changes and periodically while open.
 */
export function useServerClock() {
  const [nowMs, setNowMs] = useState<number | null>(null);
  const anchorRef = useRef<ServerClockAnchor | null>(null);
  const syncingRef = useRef(false);

  const sync = useCallback(async (): Promise<boolean> => {
    if (syncingRef.current) return false;
    syncingRef.current = true;

    const requestStartedAt = performance.now();
    try {
      const { data, error } = await supabase.rpc("get_server_time");
      const responseReceivedAt = performance.now();
      if (error || !data) return false;

      const serverTimeMs = Date.parse(data);
      if (!Number.isFinite(serverTimeMs)) return false;

      // Approximate the database timestamp's position within the request round trip.
      const requestMidpoint = (requestStartedAt + responseReceivedAt) / 2;
      const anchor = {
        serverTimeMs: serverTimeMs + (responseReceivedAt - requestMidpoint),
        monotonicTimeMs: responseReceivedAt,
      };
      anchorRef.current = anchor;
      setNowMs(anchor.serverTimeMs);
      return true;
    } catch {
      return false;
    } finally {
      syncingRef.current = false;
    }
  }, []);

  useEffect(() => {
    let active = true;

    const updateFromMonotonicClock = () => {
      const anchor = anchorRef.current;
      if (!active || !anchor) return;

      const serverNow = anchor.serverTimeMs + (performance.now() - anchor.monotonicTimeMs);
      setNowMs(serverNow);
    };
    const synchronizeWhenVisible = () => {
      if (document.visibilityState === "visible") void sync();
    };

    void sync();
    const tickTimer = window.setInterval(updateFromMonotonicClock, 1_000);
    const syncTimer = window.setInterval(() => {
      if (document.visibilityState === "visible") void sync();
    }, 30_000);

    document.addEventListener("visibilitychange", synchronizeWhenVisible);
    window.addEventListener("online", synchronizeWhenVisible);

    return () => {
      active = false;
      window.clearInterval(tickTimer);
      window.clearInterval(syncTimer);
      document.removeEventListener("visibilitychange", synchronizeWhenVisible);
      window.removeEventListener("online", synchronizeWhenVisible);
    };
  }, [sync]);

  return {
    now: nowMs ?? 0,
    ready: nowMs !== null,
    sync,
  };
}
