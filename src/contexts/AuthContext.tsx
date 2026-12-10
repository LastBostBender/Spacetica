import { createContext, useEffect, useMemo, useState, type PropsWithChildren } from "react";
import type { Session, User } from "@supabase/supabase-js";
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

  useEffect(() => {
    const handleSessionReplaced = () => {
      setSession(null);
      setLoading(false);
      void supabase.auth.signOut({ scope: "local" });
    };

    window.addEventListener("spacetica:session-replaced", handleSessionReplaced);
    return () => {
      window.removeEventListener("spacetica:session-replaced", handleSessionReplaced);
    };
  }, []);

  useEffect(() => {
    const { data: { subscription } } = supabase.auth.onAuthStateChange((event, nextSession) => {
      setSession(nextSession);
      setLoading(false);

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

  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>;
}
