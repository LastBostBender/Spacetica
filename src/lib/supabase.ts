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

const sessionReplacedMarker = "SPACETICA_SESSION_REPLACED";
const sessionReplacedEvent = "spacetica:session-replaced";
const restApiPrefix = `${supabaseUrl.replace(/\/+$/, "")}/rest/v1/`;

const sessionAwareFetch: typeof fetch = async (input, init) => {
  const response = await fetch(input, init);
  const requestUrl =
    typeof input === "string"
      ? input
      : input instanceof URL
        ? input.href
        : input.url;

  if (
    response.status === 401 &&
    requestUrl.startsWith(restApiPrefix) &&
    typeof window !== "undefined"
  ) {
    const payload = (await response.clone().json().catch(() => null)) as
      | { message?: string }
      | null;
    if (payload?.message === sessionReplacedMarker) {
      window.dispatchEvent(new Event(sessionReplacedEvent));
    }
  }

  return response;
};

const crossTabAuthLock =
  typeof navigator !== "undefined" && typeof navigator.locks?.request === "function"
    ? navigatorLock
    : undefined;

export const supabase = createClient<Database>(supabaseUrl, supabasePublishableKey, {
  auth: {
    lock: crossTabAuthLock,
    autoRefreshToken: true,
    detectSessionInUrl: true,
    persistSession: true,
  },
  global: {
    fetch: sessionAwareFetch,
  },
});
