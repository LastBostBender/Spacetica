import { useEffect, useState, type FormEvent } from "react";
import { useNavigate } from "react-router-dom";
import { Anchor, ArrowRight, Fuel, Shield } from "lucide-react";
import { supabase } from "../lib/supabase";
import { useShip } from "../hooks/useShip";
import { withWindowContext } from "../lib/navigation";
import { Button, Panel, TextField } from "../components/ui";

export function CreateShipPage() {
  const navigate = useNavigate();
  const { ship, loading } = useShip();
  const [name, setName] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    if (!loading && ship) navigate(withWindowContext("/dashboard"), { replace: true });
  }, [loading, ship, navigate]);

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const cleanName = name.trim().replace(/\s+/g, " ");

    if (!/^[\p{L}\p{N}]+(?:[ \p{L}\p{N}]){0,29}$/u.test(cleanName)) {
      setError("Usa entre 1 y 30 letras o números. Se permiten espacios, no símbolos.");
      return;
    }

    setBusy(true);
    setError(null);
    const { error: createError } = await supabase.rpc("create_ship", { p_ship_name: cleanName });

    if (createError) {
      if (createError.code === "23505" || createError.message.includes("SHIP_ALREADY_EXISTS")) {
        setError("Tu comandante ya tiene una nave registrada.");
      } else if (createError.code === "22023") {
        setError("El nombre no cumple las reglas de validación.");
      } else {
        setError(createError.message);
      }
      setBusy(false);
      return;
    }

    navigate(withWindowContext("/dashboard"), { replace: true });
  }

  if (loading || ship) {
    return <main className="flex min-h-full items-center justify-center bg-cream"><p className="font-mono text-xs uppercase tracking-[0.18em] text-muted">Preparando hangar…</p></main>;
  }

  return (
    <main className="page-grid min-h-full bg-cream px-5 py-8">
      <div className="mx-auto max-w-6xl">
        <header className="mb-9 flex items-center justify-between border-b-2 border-carbon pb-4">
          <span className="text-sm font-bold uppercase tracking-[0.2em]">Spacetica</span>
          <span className="font-mono text-[10px] uppercase tracking-[0.15em] text-muted">Hangar / 001</span>
        </header>
        <div className="grid gap-8 md:grid-cols-12">
          <section className="md:col-span-7">
            <p className="mb-4 text-[10px] font-semibold uppercase tracking-[0.2em] text-swissred">Protocolo de botadura</p>
            <h1 className="max-w-2xl text-5xl font-semibold leading-[0.95] tracking-swiss">Bautiza tu fragata neo-modular.</h1>
            <p className="mt-5 max-w-lg text-sm leading-6 text-muted">Toda expedición comienza con una nave. Asigna un nombre a tu Cangrejo espacial y confirma su registro.</p>
            <form onSubmit={handleSubmit} className="mt-9 max-w-lg space-y-6">
              <TextField label="Nombre de la nave" name="shipName" maxLength={30} autoComplete="off" placeholder="Ej. Horizonte" value={name} onChange={(event) => setName(event.target.value)} hint="Máximo 30 caracteres. Letras, números y espacios." required />
              {error ? <p role="alert" className="text-sm text-swissred">{error}</p> : null}
              <Button type="submit" disabled={busy || name.trim().length === 0}>{busy ? "Botando nave…" : "Botar la nave"} <ArrowRight size={16} strokeWidth={1.5} /></Button>
            </form>
          </section>
          <aside className="md:col-span-5">
            <Panel className="space-y-6">
              <div className="flex items-center justify-between"><span className="text-[10px] font-semibold uppercase tracking-[0.18em] text-muted">Vista previa / 01</span><Anchor size={18} strokeWidth={1.5} /></div>
              <div className="border-b border-hairline pb-5">
                <p className="text-[10px] uppercase tracking-[0.16em] text-muted">Identificador de nave</p>
                <p className="mt-3 min-h-10 break-words text-3xl font-semibold tracking-swiss">{name.trim() || "Nombre pendiente"}</p>
                <p className="mt-3 text-[10px] uppercase tracking-[0.14em] text-muted">Cangrejo espacial / Fragata neo-modular</p>
              </div>
              <div className="space-y-4">
                <div className="flex items-center justify-between text-xs"><span className="flex items-center gap-2 uppercase tracking-[0.12em]"><Shield size={15} /> IC</span><span className="font-mono">100 / 100</span></div>
                <div className="flex items-center justify-between text-xs"><span className="flex items-center gap-2 uppercase tracking-[0.12em]"><Fuel size={15} /> Combustible</span><span className="font-mono">100 / 100</span></div>
                <div className="flex items-center justify-between border-t border-hairline pt-4 text-xs"><span className="uppercase tracking-[0.12em]">Créditos</span><span className="font-mono">0</span></div>
              </div>
            </Panel>
            <p className="mt-4 text-[10px] uppercase leading-5 tracking-[0.12em] text-muted">Los parámetros iniciales se asignan en PostgreSQL. El cliente no puede modificarlos durante la botadura.</p>
          </aside>
        </div>
      </div>
    </main>
  );
}
