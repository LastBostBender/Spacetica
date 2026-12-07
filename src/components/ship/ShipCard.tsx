import { Coins, Fuel, Shield, Ship as ShipIcon, MapPin } from "lucide-react";
import type { Ship, System } from "../../types/database";
import { Panel } from "../ui";

function formatAxisCoordinate(value: number): string {
  if (value === 0) return "A";
  return `${value < 0 ? "-" : ""}${String.fromCharCode(65 + Math.abs(value))}`;
}

export function ShipCard({ ship, system }: { ship: Ship; system: System }) {
  const coordinate = [
    formatAxisCoordinate(system.x),
    formatAxisCoordinate(system.y),
    formatAxisCoordinate(system.z),
  ].join(", ");

  const stats = [
    { label: "Integridad del casco", value: ship.hull_integrity, max: ship.max_hull, icon: Shield, unit: "IC" },
    { label: "Combustible", value: ship.fuel, max: ship.max_fuel, icon: Fuel, unit: "UN" },
  ];

  return (
    <Panel className="space-y-7">
      <div className="flex items-start justify-between gap-4">
        <div>
          <p className="mb-2 text-[10px] font-semibold uppercase tracking-[0.2em] text-muted">Registro de nave / 001</p>
          <h2 className="text-3xl font-semibold tracking-swiss md:text-4xl">{ship.name}</h2>
          <p className="mt-2 text-xs uppercase tracking-[0.16em] text-muted">Cangrejo espacial · Fragata neo-modular</p>
        </div>
        <ShipIcon size={28} strokeWidth={1.5} />
      </div>
      <div className="border-t border-hairline pt-5">
        <p className="mb-3 flex items-center gap-2 text-[10px] font-semibold uppercase tracking-[0.16em] text-muted">
          <MapPin size={14} strokeWidth={1.5} /> Ubicación actual
        </p>
        <h3 className="text-2xl font-semibold tracking-swiss">Estás en {system.name}</h3>
        <p className="mt-2 font-mono text-[11px] uppercase tracking-[0.12em] text-muted">
          [{coordinate}] · Planeta {ship.planet_number}
        </p>
      </div>
      <div className="grid gap-6 border-t border-hairline pt-6 sm:grid-cols-2">
        {stats.map((stat) => {
          const Icon = stat.icon;
          const percentage = stat.max > 0 ? (stat.value / stat.max) * 100 : 0;
          return (
            <div key={stat.label} className="space-y-3">
              <div className="flex items-center justify-between gap-3">
                <span className="flex items-center gap-2 text-[10px] font-semibold uppercase tracking-[0.14em]"><Icon size={15} strokeWidth={1.5} /> {stat.label}</span>
                <span className="font-mono text-xs tabular-nums">{stat.value}/{stat.max} {stat.unit}</span>
              </div>
              <div className="h-2 border border-carbon p-[1px]">
                <div className="h-full bg-carbon" style={{ width: `${percentage}%` }} />
              </div>
            </div>
          );
        })}
      </div>
      <div className="flex items-center justify-between border-t border-hairline pt-5">
        <span className="flex items-center gap-2 text-[10px] font-semibold uppercase tracking-[0.14em]"><Coins size={15} strokeWidth={1.5} /> Créditos</span>
        <span className="font-mono text-2xl tabular-nums">{ship.credits.toLocaleString("es-ES")}</span>
      </div>
    </Panel>
  );
}
