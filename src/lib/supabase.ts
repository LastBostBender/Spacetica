import { createClient } from "@supabase/supabase-js";
import { navigatorLock } from "@supabase/auth-js";
import type { Database } from "../types/database";

const supabaseUrl = import.meta.env.VITE_SUPABASE_URL;
const supabasePublishableKey = import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY;

if (!supabaseUrl || !supabasePublishableKey) {
  throw new Error(
    "Faltan VITE_SUPABASE_URL o VITE_SUPABASE_PUBLISHABLE_KEY. Configura .env.local.",
  );
}

const dataHoleEvent = "spacetica:data-hole";
const supabaseBaseUrl = supabaseUrl.replace(/\/+$/, "");

const sessionAwareFetch: typeof fetch = async (input, init) => {
  const response = await fetch(input, init);
  const requestUrl =
    typeof input === "string"
      ? input
      : input instanceof URL
        ? input.href
        : input.url;

  if (
    !response.ok &&
    requestUrl.startsWith(`${supabaseBaseUrl}/`) &&
    !requestUrl.includes("/auth/v1/") &&
    typeof window !== "undefined"
  ) {
    const payload = (await response.clone().json().catch(() => null)) as
      | {
          code?: string;
          message?: string;
          error?: string;
          error_description?: string;
        }
      | null;
    const code = payload?.code ?? "";
    const message = [
      payload?.message,
      payload?.error,
      payload?.error_description,
    ].filter(Boolean).join(" ").toLowerCase();

    const sessionWasReplaced =
      code === "PT401" || message.includes("spacetica_session_replaced");

    if (sessionWasReplaced) {
      window.dispatchEvent(new Event(dataHoleEvent));
    }
  }

  return response;
};

const crossTabAuthLock =
  typeof navigator !== "undefined" && typeof navigator.locks?.request === "function"
    ? navigatorLock
    : undefined;

const hasCrossTabLocks = crossTabAuthLock !== undefined;

export const supabase = createClient<Database>(supabaseUrl, supabasePublishableKey, {
  auth: {
    lock: crossTabAuthLock,
    // Only the visible tab holding this lock runs the refresh timer.
    // This prevents multiple tabs rotating the same persisted refresh token.
    autoRefreshToken: !hasCrossTabLocks,
    detectSessionInUrl: true,
    persistSession: true,
  },
  global: {
    fetch: sessionAwareFetch,
  },
});

let releaseRefreshLeadership: (() => void) | null = null;
let refreshLeadershipRequestPending = false;

function releaseRefreshLeader(): void {
  const release = releaseRefreshLeadership;
  releaseRefreshLeadership = null;
  release?.();
}

function acquireRefreshLeadership(): void {
  if (
    !hasCrossTabLocks ||
    typeof document === "undefined" ||
    document.visibilityState !== "visible" ||
    refreshLeadershipRequestPending ||
    releaseRefreshLeadership
  ) return;

  refreshLeadershipRequestPending = true;

  void navigator.locks.request(
    "spacetica:supabase-auth-refresh-leader",
    { mode: "exclusive", ifAvailable: true },
    async (lock) => {
      refreshLeadershipRequestPending = false;
      if (!lock || document.visibilityState !== "visible") return;

      supabase.auth.startAutoRefresh();
      await new Promise<void>((resolve) => {
        releaseRefreshLeadership = resolve;
      });
      await supabase.auth.stopAutoRefresh();
    },
  ).catch(() => {
    refreshLeadershipRequestPending = false;
    // Preserve authentication if Web Locks becomes unavailable at runtime.
    supabase.auth.startAutoRefresh();
  });
}

if (hasCrossTabLocks && typeof document !== "undefined") {
  const handleVisibilityChange = () => {
    if (document.visibilityState === "visible") {
      acquireRefreshLeadership();
    } else {
      releaseRefreshLeader();
    }
  };

  document.addEventListener("visibilitychange", handleVisibilityChange);
  window.addEventListener("pagehide", releaseRefreshLeader);
  acquireRefreshLeadership();

  if (import.meta.hot) {
    import.meta.hot.dispose(() => {
      document.removeEventListener("visibilitychange", handleVisibilityChange);
      window.removeEventListener("pagehide", releaseRefreshLeader);
      releaseRefreshLeader();
    });
  }
}

if (import.meta.hot) {
  import.meta.hot.dispose(() => {
    supabase.auth.dispose();
  });
}
