import { createContext, useEffect, useMemo, useRef, useState, type PropsWithChildren } from "react";
import type { Session, User } from "@supabase/supabase-js";
import { DataHoleOverlay } from "../components/DataHoleOverlay";
import { supabase } from "../lib/supabase";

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
  const sessionRecoveryInFlight = useRef(false);
  const lastSessionRecoveryAt = useRef(0);

  useEffect(() => {
    const handleDataHole = () => setDataHoleActive(true);

    window.addEventListener("spacetica:data-hole", handleDataHole);
    return () => {
      window.removeEventListener("spacetica:data-hole", handleDataHole);
    };
  }, []);

  useEffect(() => {
    const handleSessionRecovery = () => {
      const now = Date.now();
      if (
        sessionRecoveryInFlight.current ||
        now - lastSessionRecoveryAt.current < 5_000
      ) return;

      sessionRecoveryInFlight.current = true;
      lastSessionRecoveryAt.current = now;

      void supabase.auth.refreshSession()
        .then(({ data, error }) => {
          if (!error && data.session) setSession(data.session);
        })
        .catch(() => undefined)
        .finally(() => {
          sessionRecoveryInFlight.current = false;
        });
    };

    window.addEventListener("spacetica:auth-recovery-needed", handleSessionRecovery);
    return () => {
      window.removeEventListener("spacetica:auth-recovery-needed", handleSessionRecovery);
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
    const { data: { subscription } } = supabase.auth.onAuthStateChange((event, nextSession) => {
      setSession(nextSession);
      setLoading(false);

      if (event === "SIGNED_IN") {
        setDataHoleActive(false);
      }

      if (event === "SIGNED_IN" || event === "TOKEN_REFRESHED") {
        setAuthRevision((revision) => revision + 1);
      }
    });

    return () => {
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
