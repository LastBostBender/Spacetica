import { createContext, useEffect, useMemo, useRef, useState, type PropsWithChildren } from "react";
import type { Session, User } from "@supabase/supabase-js";
import { DataHoleOverlay } from "../components/DataHoleOverlay";
import { logAuthDiagnostic, supabase } from "../lib/supabase";

type AuthContextValue = {
  session: Session | null;
  user: User | null;
  loading: boolean;
  authRevision: number;
};
export const AuthContext = createContext<AuthContextValue | undefined>(undefined);

export function AuthProvider({ children }: PropsWithChildren) {
  const [session, setSession] = useState<Session | null>(null);
  const [loading, setLoading] = useState(true);
  const [authRevision, setAuthRevision] = useState(0);
  const [dataHoleActive, setDataHoleActive] = useState(false);
  const appContentRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const handleDataHole = () => setDataHoleActive(true);

    window.addEventListener("spacetica:data-hole", handleDataHole);
    return () => {
      window.removeEventListener("spacetica:data-hole", handleDataHole);
    };
  }, []);

  useEffect(() => {
    const appContent = appContentRef.current;
    if (!appContent) return;

    appContent.inert = dataHoleActive;
    return () => {
      appContent.inert = false;
    };
  }, [dataHoleActive]);

  useEffect(() => {
    logAuthDiagnostic("auth_listener_subscribing");
    const { data: { subscription } } = supabase.auth.onAuthStateChange((event, nextSession) => {
      logAuthDiagnostic("auth_state_changed", {
        authEvent: event,
        hasSession: nextSession !== null,
        expiresAt: nextSession?.expires_at ?? null,
        expiresInSeconds: nextSession?.expires_in ?? null,
      });

      setSession(nextSession);
      setLoading(false);

      if (event === "SIGNED_IN") {
        setDataHoleActive(false);
      }

      if (event === "SIGNED_IN" || event === "SIGNED_OUT") {
        setAuthRevision((revision) => revision + 1);
      }
    });

    return () => {
      logAuthDiagnostic("auth_listener_unsubscribing");
      subscription.unsubscribe();
    };
  }, []);

  const value = useMemo(
    () => ({ session, user: session?.user ?? null, loading, authRevision }),
    [session, loading, authRevision],
  );

  return (
    <AuthContext.Provider value={value}>
      <div
        ref={appContentRef}
        className="auth-app-content"
        aria-hidden={dataHoleActive ? "true" : undefined}
      >
        {children}
      </div>
      {dataHoleActive ? <DataHoleOverlay /> : null}
    </AuthContext.Provider>
  );
}
