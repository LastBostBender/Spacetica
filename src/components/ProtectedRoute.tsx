import type { PropsWithChildren } from "react";
import { Navigate, useLocation } from "react-router-dom";
import { useAuth } from "../hooks/useAuth";
import { withWindowContext } from "../lib/navigation";

export function ProtectedRoute({ children }: PropsWithChildren) {
  const { user, loading } = useAuth();
  const location = useLocation();

  if (loading) {
    return (
      <main className="flex min-h-full items-center justify-center bg-cream px-6">
        <p className="font-mono text-xs uppercase tracking-[0.18em] text-muted">Verificando identidad…</p>
      </main>
    );
  }

  if (!user) {
    return <Navigate to={withWindowContext("/login")} replace state={{ from: location }} />;
  }

  return children;
}
