import { useEffect } from "react";
import { useNavigate } from "react-router-dom";
import { LogOut, Radar, Store, Users } from "lucide-react";
import { useAuth } from "../hooks/useAuth";
import { useShip } from "../hooks/useShip";
import { supabase } from "../lib/supabase";
import { withWindowContext } from "../lib/navigation";
import { ShipCard } from "../components/ship/ShipCard";
import { Button } from "../components/ui";

const futureModules = [
  { title: "Misiones", description: "Rutas, encargos y exploración.", icon: Radar },
  { title: "Mercado", description: "Intercambio y economía galáctica.", icon: Store },
  { title: "Agencia de tripulación", description: "Reclutamiento y especializaciones.", icon: Users },
];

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
    return <main className="flex min-h-full items-center justify-center bg-cream"><p className="font-mono text-xs uppercase tracking-[0.18em] text-muted">Sincronizando hangar…</p></main>;
  }

  if (error) {
    return (
      <main className="flex min-h-full items-center justify-center bg-cream px-6 py-10">
        <div className="w-full max-w-lg border-2 border-swissred p-6">
          <p className="text-[10px] font-semibold uppercase tracking-[0.18em] text-swissred">Error de sincronización</p>
          <h1 className="mt-4 text-3xl font-semibold tracking-swiss">No se pudo cargar tu nave.</h1>
          <p role="alert" className="mt-4 break-words text-sm text-muted">{error}</p>
          <Button className="mt-7" onClick={() => window.location.reload()}>Reintentar</Button>
        </div>
      </main>
    );
  }

  if (!ship) {
    return <main className="flex min-h-full items-center justify-center bg-cream"><p className="font-mono text-xs uppercase tracking-[0.18em] text-muted">Abriendo hangar…</p></main>;
  }

  if (!system) {
    return <main className="flex min-h-full items-center justify-center bg-cream"><p role="alert" className="px-6 text-center text-sm text-swissred">No se pudo resolver el sistema de la ubicación actual.</p></main>;
  }

  return (
    <main className="page-grid min-h-full bg-cream px-5 py-7">
      <div className="mx-auto max-w-6xl">
        <header className="mb-9 flex flex-wrap items-center justify-between gap-4 border-b-2 border-carbon pb-4">
          <div><p className="text-sm font-bold uppercase tracking-[0.2em]">Spacetica</p><p className="mt-1 font-mono text-[9px] uppercase tracking-[0.14em] text-muted">Centro de mando</p></div>
          <div className="flex items-center gap-3">
            <span className="hidden max-w-[130px] truncate text-[10px] text-muted sm:inline">{user?.email}</span>
            <Button variant="secondary" className="min-h-10 px-3 py-2 text-[10px]" onClick={handleSignOut}>Salir <LogOut size={14} strokeWidth={1.5} /></Button>
          </div>
        </header>
        <section className="mb-9">
          <p className="mb-3 text-[10px] font-semibold uppercase tracking-[0.2em] text-swissred">Panel del comandante / 001</p>
          <h1 className="text-5xl font-semibold leading-[0.94] tracking-swiss">Tu expedición comienza.</h1>
          <p className="mt-4 max-w-xl text-sm leading-6 text-muted">Estado operativo de tu nave y accesos a los módulos de Spacetica.</p>
        </section>
        <div className="grid gap-8 md:grid-cols-12">
          <section className="md:col-span-7"><ShipCard ship={ship} system={system} /></section>
          <section className="md:col-span-5">
            <div className="mb-3 flex items-center justify-between border-b border-carbon pb-3"><h2 className="text-xs font-semibold uppercase tracking-[0.16em]">Módulos de navegación</h2><span className="font-mono text-[10px] text-muted">03 / 03</span></div>
            <div className="divide-y divide-hairline border-y border-hairline">
              {futureModules.map((module, index) => {
                const Icon = module.icon;
                return (
                  <div key={module.title} className="flex items-start gap-4 py-4 opacity-55">
                    <span className="font-mono text-[10px] text-muted">0{index + 1}</span><Icon size={18} strokeWidth={1.5} />
                    <div><h3 className="text-sm font-semibold uppercase tracking-[0.08em]">{module.title}</h3><p className="mt-1 text-xs text-muted">{module.description}</p><span className="mt-2 inline-block text-[9px] font-semibold uppercase tracking-[0.16em] text-swissred">Próximamente</span></div>
                  </div>
                );
              })}
            </div>
          </section>
        </div>
        <footer className="mt-10 border-t border-hairline pt-4 font-mono text-[9px] uppercase tracking-[0.15em] text-muted">Spacetica / Interfaz de mando / Build 0.2.0</footer>
      </div>
    </main>
  );
}
