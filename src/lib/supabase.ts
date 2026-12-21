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
const supabaseBaseUrl = supabaseUrl.replace(/\\/+$/, "");
const diagnosticPrefix = "[Spacetica Auth Diagnostics]";
const diagnosticClientInstanceId =
  typeof crypto !== "undefined" && typeof crypto.randomUUID === "function"
    ? crypto.randomUUID()
    : `client-${Date.now()}-${Math.random().toString(36).slice(2)}`;
const diagnosticTabId = (() => {
  if (typeof window === "undefined") return "server";
  try {
    const storageKey = "spacetica:auth-diagnostic-tab-id";
    const existing = window.sessionStorage.getItem(storageKey);
    if (existing) return existing;
    const created =
      typeof crypto !== "undefined" && typeof crypto.randomUUID === "function"
        ? crypto.randomUUID()
        : `tab-${Date.now()}-${Math.random().toString(36).slice(2)}`;
    window.sessionStorage.setItem(storageKey, created);
    return created;
  } catch {
    return "session-storage-unavailable";
  }
})();
let refreshRequestSequence = 0;

export function logAuthDiagnostic(
  event: string,
  details: Record<string, string | number | boolean | null> = {},
): void {
  if (typeof console === "undefined") return;
  console.info(diagnosticPrefix, {
    event,
    timestamp: new Date().toISOString(),
    clientInstanceId: diagnosticClientInstanceId,
    tabId: diagnosticTabId,
    origin: typeof window === "undefined" ? null : window.location.origin,
    visibilityState:
      typeof document === "undefined" ? null : document.visibilityState,
    hasFocus:
      typeof document === "undefined" ? null : document.hasFocus(),
    webLocksAvailable:
      typeof navigator !== "undefined" &&
      typeof navigator.locks?.request === "function",
    ...details,
  });
}

logAuthDiagnostic("client_initialized", {
  mode: import.meta.env.MODE,
});

const getRequestUrl = (input: RequestInfo | URL): string =>
  typeof input === "string"
    ? input
    : input instanceof URL
      ? input.href
      : input.url;

const sessionAwareFetch: typeof fetch = async (input, init) => {
  const requestUrl = getRequestUrl(input);
  const isRefreshRequest =
    requestUrl.startsWith(`${supabaseBaseUrl}/auth/v1/token`) &&
    requestUrl.includes("grant_type=refresh_token");
  const requestSequence = isRefreshRequest ? ++refreshRequestSequence : null;
  const requestStartedAt = isRefreshRequest ? performance.now() : null;

  if (isRefreshRequest) {
    logAuthDiagnostic("refresh_request_started", {
      requestSequence: requestSequence!,
      callStack: new Error("Refresh request call stack").stack ?? "unavailable",
    });
  }

  let response: Response;
  try {
    response = await fetch(input, init);
  } catch (error) {
    if (isRefreshRequest) {
      logAuthDiagnostic("refresh_request_failed", {
        requestSequence: requestSequence!,
        durationMs: Math.round(performance.now() - requestStartedAt!),
        errorName: error instanceof Error ? error.name : "unknown",
      });
    }
    throw error;
  }

  if (isRefreshRequest) {
    logAuthDiagnostic("refresh_request_completed", {
      requestSequence: requestSequence!,
      status: response.status,
      ok: response.ok,
      durationMs: Math.round(performance.now() - requestStartedAt!),
    });
  }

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

if (import.meta.hot) {
  import.meta.hot.dispose(() => {
    logAuthDiagnostic("client_disposed_by_hmr");
    supabase.auth.dispose();
  });
}
