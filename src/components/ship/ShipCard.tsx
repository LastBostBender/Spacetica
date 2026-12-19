import { Blend, Fuel, Shield, Ship as ShipIcon } from "lucide-react";
import { formatCredits } from "../../lib/credits";
import { formatFuelQuantity } from "../../lib/shipResources";
import { formatDisplayNumber } from "../../lib/numberFormat";
import type { Ship } from "../../types/database";
import { Panel } from "../ui";

export function ShipCard({ ship }: { ship: Ship }) {
  const stats = [
    {
      label: "Integridad del casco",
      value: ship.hull_integrity,
      max: ship.max_hull,
      display: formatDisplayNumber(ship.hull_integrity) + "/" + formatDisplayNumber(ship.max_hull) + " IC",
      icon: Shield,
    },
    {
      label: "Combustible",
      value: ship.fuel,
      max: ship.max_fuel,
      display: formatFuelQuantity(ship.fuel, ship.fuel_quantity_unit, ship.fuel_units_per_unit)
        + " / " + formatFuelQuantity(ship.max_fuel, ship.fuel_quantity_unit, ship.fuel_units_per_unit),
      icon: Fuel,
    },
  ];

  return (
    <Panel className="space-y-7">
      <div className="flex items-start justify-between gap-4">
        <div>
          <p className="mb-2 text-[10px] font-semibold uppercase tracking-[0.2em] text-muted">Registro de nave / 001</p>
          <h2 className="text-3xl font-semibold tracking-swiss">{ship.name}</h2>
          <p className="mt-2 text-xs uppercase tracking-[0.16em] text-muted">Cangrejo espacial · Fragata neo-modular</p>
        </div>
        <ShipIcon size={28} strokeWidth={1.5} />
      </div>
      <div className="grid gap-6 border-t border-hairline pt-6">
        {stats.map((stat) => {
          const Icon = stat.icon;
          const percentage = stat.max > 0 ? (stat.value / stat.max) * 100 : 0;
          return (
            <div key={stat.label} className="space-y-3">
              <div className="flex items-center justify-between gap-3">
                <span className="flex items-center gap-2 text-[10px] font-semibold uppercase tracking-[0.14em]"><Icon size={15} strokeWidth={1.5} /> {stat.label}</span>
                <span className="font-mono text-xs tabular-nums">{stat.display}</span>
              </div>
              <div className="h-2 border border-carbon p-[1px]">
                <div className="h-full bg-carbon" style={{ width: `${percentage}%` }} />
              </div>
            </div>
          );
        })}
      </div>
      <div className="flex items-center justify-between border-t border-hairline pt-5">
        <span className="flex items-center gap-2 text-[10px] font-semibold uppercase tracking-[0.14em]"><Blend size={15} strokeWidth={1.5} /> Créditos</span>
        <span className="font-mono text-2xl tabular-nums">{formatCredits(ship.credits)}</span>
      </div>
    </Panel>
  );
}
