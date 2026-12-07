import { useEffect } from "react";
import { useNavigate } from "react-router-dom";
import { LogOut, MapPin } from "lucide-react";
import { useAuth } from "../hooks/useAuth";
import { useShip } from "../hooks/useShip";
import { supabase } from "../lib/supabase";
import { withWindowContext } from "../lib/navigation";
import { ShipCard } from "../components/ship/ShipCard";
import { Button, Panel } from "../components/ui";

function formatAxisCoordinate(value: number): string {
  if (value === 0) return "A";
  return `${value < 0 ? "-" : ""}${String.fromCharCode(65 + Math.abs(value))}`;
}

export function DashboardPage() {
  const { user } = useAuth();
  const { ship, system, loading, error } = useShip();
  const navigate = useNavigate();

  useEffect(() => {
    if (!loading && !error && !ship) navigate(withWindowContext("/create-ship"), { replace: true });
  }, [loading, error, ship, navigate]);

  async function handleSignOut() {
    const { error: signOutError } = await supabase.auth.signOut();
    if (!signOutError) navigate(withWindowContext("/login"), { replace: true });
  }

  if (loading) {
    return <main className="flex min-h-full items-center justify-center bg-cream"><p className="font-mono text-xs uppercase tracking-[0.18em] text-muted">Localizando nave…</p></main>;
  }

  if (error) {
    return (
      <main className="flex min-h-full items-center justify-center bg-cream px-6 py-10">
        <div className="w-full max-w-lg border-2 border-swissred p-6">
          <p className="text-[10px] font-semibold uppercase tracking-[0.18em] text-swissred">Error de localización</p>
          <h1 className="mt-4 text-3xl font-semibold tracking-swiss">No se pudo localizar tu nave.</h1>
          <p role="alert" className="mt-4 break-words text-sm text-muted">{error}</p>
          <Button className="mt-7" onClick={() => window.location.reload()}>Reintentar</Button>
        </div>
      </main>
    );
  }

  if (!ship) {
    return <main className="flex min-h-full items-center justify-center bg-cream"><p className="font-mono text-xs uppercase tracking-[0.18em] text-muted">Abriendo puerto…</p></main>;
  }

  if (!system) {
    return <main className="flex min-h-full items-center justify-center bg-cream"><p role="alert" className="px-6 text-center text-sm text-swissred">No se pudo resolver el sistema de la ubicación actual.</p></main>;
  }

  const coordinate = [
    formatAxisCoordinate(system.x),
    formatAxisCoordinate(system.y),
    formatAxisCoordinate(system.z),
  ].join(", ");
  const isAtJumpPort = ship.planet_number === system.jump_port_planet;

  return (
    <main className="page-grid min-h-full bg-cream px-5 py-7">
      <div className="mx-auto max-w-2xl">
        <header className="mb-10 flex items-center justify-between gap-4 border-b-2 border-carbon pb-4">
          <div>
            <p className="text-sm font-bold uppercase tracking-[0.2em]">Spacetica</p>
            <p className="mt-1 font-mono text-[9px] uppercase tracking-[0.14em] text-muted">Puerto / Centro de operaciones</p>
          </div>
          <div className="flex items-center gap-3">
            <span className="hidden max-w-[130px] truncate text-[10px] text-muted sm:inline">{user?.email}</span>
            <Button variant="secondary" className="min-h-10 px-3 py-2 text-[10px]" onClick={handleSignOut}>Salir <LogOut size={14} strokeWidth={1.5} /></Button>
          </div>
        </header>

        <section className="mb-8">
          <p className="mb-3 flex items-center gap-2 text-[10px] font-semibold uppercase tracking-[0.2em] text-swissred">
            <MapPin size={14} strokeWidth={1.7} /> {isAtJumpPort ? "Puerto de salto" : "Instalación planetaria"}
          </p>
          <h1 className="text-5xl font-semibold leading-[0.94] tracking-swiss">{system.name}</h1>
          <p className="mt-4 font-mono text-xs uppercase tracking-[0.14em] text-muted">[{coordinate}]</p>
        </section>

        <Panel className="mb-8 space-y-3">
          <p className="text-[10px] font-semibold uppercase tracking-[0.18em] text-muted">Ubicación de la nave</p>
          <div className="flex items-baseline justify-between gap-4">
            <h2 className="text-2xl font-semibold tracking-swiss">Planeta {ship.planet_number}</h2>
            <span className="text-right text-[9px] font-semibold uppercase tracking-[0.14em] text-swissred">
              {isAtJumpPort ? "Puerto de salto" : "Ubicación planetaria"}
            </span>
          </div>
          <p className="text-xs leading-5 text-muted">
            {isAtJumpPort
              ? "Tu nave está atracada en el puerto de salto de este sistema."
              : "Tu nave se encuentra en este planeta."}
          </p>
        </Panel>

        <section>
          <div className="mb-3 border-b border-carbon pb-3">
            <h2 className="text-xs font-semibold uppercase tracking-[0.16em]">Tu nave</h2>
          </div>
          <ShipCard ship={ship} />
        </section>

        <footer className="mt-10 border-t border-hairline pt-4 font-mono text-[9px] uppercase tracking-[0.15em] text-muted">
          Spacetica / Universo compartido / Build 0.2.0
        </footer>
      </div>
    </main>
  );
}
