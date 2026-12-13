import { createClient } from "@supabase/supabase-js";
import type { Database } from "../types/database";

const supabaseUrl = import.meta.env.VITE_SUPABASE_URL;
const supabasePublishableKey = import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY;

if (!supabaseUrl || !supabasePublishableKey) {
  throw new Error(
    "Faltan VITE_SUPABASE_URL o VITE_SUPABASE_PUBLISHABLE_KEY. Configura .env.local.",
  );
}

const dataHoleEvent = "spacetica:data-hole";
const sessionRecoveryEvent = "spacetica:auth-recovery-needed";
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
    } else if (
      response.status === 401 ||
      ["PGRST301", "PGRST302"].includes(code) ||
      /jwt expired|invalid jwt|not authenticated|unauthorized/.test(message)
    ) {
      window.dispatchEvent(new Event(sessionRecoveryEvent));
    }
  }

  return response;
};

export const supabase = createClient<Database>(supabaseUrl, supabasePublishableKey, {
  auth: {
    autoRefreshToken: true,
    detectSessionInUrl: true,
    persistSession: true,
  },
  global: {
    fetch: sessionAwareFetch,
  },
});
