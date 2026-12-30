import { useEffect, useRef, useState } from "react";
import { Link, useNavigate } from "react-router-dom";
import { supabase } from "../lib/supabase";
import { getUserEntryRoute, withWindowContext } from "../lib/navigation";

type CallbackResult = { destination: string } | { message: string };

export function AuthCallbackPage() {
  const navigate = useNavigate();
  const [message, setMessage] = useState("Validando credenciales…");
  const completion = useRef<Promise<CallbackResult> | null>(null);

  useEffect(() => {
    let active = true;

    if (!completion.current) {
      completion.current = (async (): Promise<CallbackResult> => {
        const callbackParams = new URLSearchParams(window.location.hash.slice(1));
        const callbackError =
          callbackParams.get("error_description") ??
          new URLSearchParams(window.location.search).get("error_description");

        if (callbackError) return { message: callbackError };

        const { data, error } = await supabase.auth.getSession();
        if (error || !data.session?.user) {
          return {
            message: "No se pudo completar la autenticación. El enlace puede haber caducado. Regresa al acceso e inténtalo de nuevo.",
          };
        }

        const destination = await getUserEntryRoute(data.session.user.id);
        return { destination };
      })().catch(() => ({
        message: "No se pudo completar la autenticación. Regresa al acceso e inténtalo de nuevo.",
      }));
    }

    void completion.current.then((result) => {
      if (!active) return;
      if ("message" in result) {
        setMessage(result.message);
      } else {
        navigate(withWindowContext(result.destination), { replace: true });
      }
    });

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
