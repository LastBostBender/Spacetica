import { createContext, useEffect, useMemo, useState, type PropsWithChildren } from "react";
import type { Session, User } from "@supabase/supabase-js";
import { supabase } from "../lib/supabase";

type AuthContextValue = { session: Session | null; user: User | null; loading: boolean };
export const AuthContext = createContext<AuthContextValue | undefined>(undefined);

export function AuthProvider({ children }: PropsWithChildren) {
  const [session, setSession] = useState<Session | null>(null);
  const [sessionExpired, setSessionExpired] = useState(false);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    const handleSessionReplaced = () => {
      setSession(null);
      setSessionExpired(false);
      setLoading(false);
      void supabase.auth.signOut({ scope: "local" });
    };

    window.addEventListener("spacetica:session-replaced", handleSessionReplaced);
    return () => {
      window.removeEventListener("spacetica:session-replaced", handleSessionReplaced);
    };
  }, []);

  useEffect(() => {
    let active = true;
    let authEventReceived = false;

    const { data: { subscription } } = supabase.auth.onAuthStateChange((_event, nextSession) => {
      authEventReceived = true;
      if (active) {
        setSession(nextSession);
        setSessionExpired(false);
        setLoading(false);
      }
    });

    void supabase.auth.getSession().then(({ data, error }) => {
      if (active && !authEventReceived) {
        setSession(error ? null : data.session);
        setSessionExpired(false);
        setLoading(false);
      }
    });

    return () => {
      active = false;
      subscription.unsubscribe();
    };
  }, []);

  useEffect(() => {
    const expiresAt = session?.expires_at;
    if (expiresAt === undefined) {
      setSessionExpired(false);
      return;
    }

    const checkExpiry = () => {
      setSessionExpired(expiresAt * 1_000 + 20_000 < Date.now());
    };
    checkExpiry();
    const timer = window.setInterval(checkExpiry, 5_000);
    return () => window.clearInterval(timer);
  }, [session?.expires_at]);

  const value = useMemo(
    () => ({ session, user: sessionExpired ? null : session?.user ?? null, loading }),
    [session, sessionExpired, loading],
  );

  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>;
}
