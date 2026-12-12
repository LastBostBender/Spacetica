import { useEffect, useState } from "react";
import { Link, useNavigate } from "react-router-dom";
import { supabase } from "../lib/supabase";
import { ensureSingleActiveSession } from "../lib/authSessions";
import { getUserEntryRoute, withWindowContext } from "../lib/navigation";

export function AuthCallbackPage() {
  const navigate = useNavigate();
  const [message, setMessage] = useState("Validando credenciales…");

  useEffect(() => {
    let active = true;

    async function completeSignIn() {
      const callbackParams = new URLSearchParams(window.location.hash.slice(1));
      const callbackError =
        callbackParams.get("error_description") ??
        new URLSearchParams(window.location.search).get("error_description");

      if (callbackError) {
        setMessage(callbackError);
        return;
      }

      const { data, error } = await supabase.auth.getSession();
      if (!active) return;

      if (error || !data.session?.user) {
        setMessage("No se pudo completar la autenticación. El enlace puede haber caducado. Regresa al acceso e inténtalo de nuevo.");
        return;
      }

      try {
        await ensureSingleActiveSession();
        if (!active) return;
        const destination = await getUserEntryRoute(data.session.user.id);
        if (active) navigate(withWindowContext(destination), { replace: true });
      } catch {
        if (active) setMessage("La sesión se inició, pero no se pudieron cerrar las sesiones anteriores o consultar el registro de la nave. Vuelve al acceso e inténtalo de nuevo.");
      }
    }

    void completeSignIn();
    return () => { active = false; };
  }, [navigate]);

  return (
    <main className="flex min-h-full items-center justify-center bg-cream px-6">
      <div className="max-w-md space-y-4 text-center">
        <p className="font-mono text-xs uppercase tracking-[0.18em] text-muted">Spacetica / Auth callback</p>
        {message === "Validando credenciales…" ? <p className="loading-label">{message}</p> : <h1 className="text-3xl font-semibold tracking-swiss">{message}</h1>}
        <Link to={withWindowContext("/login")} className="text-xs font-semibold uppercase tracking-[0.14em] underline decoration-swissred decoration-2 underline-offset-4">Volver al acceso</Link>
      </div>
    </main>
  );
}
