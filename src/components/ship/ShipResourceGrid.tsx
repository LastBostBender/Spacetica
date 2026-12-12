import { Droplets, Fuel, Shield, Utensils } from "lucide-react";
import type { LucideIcon } from "lucide-react";
import type { Ship } from "../../types/database";

type ShipResource = {
  key: "hull" | "fuel" | "food" | "water";
  label: string;
  current: number;
  maximum: number;
  icon: LucideIcon;
};

const numberFormat = new Intl.NumberFormat("es-ES", { maximumFractionDigits: 2 });
const format = (value: number) => numberFormat.format(value);

function ResourceGauge({ resource }: { resource: ShipResource }) {
  const percentage = resource.maximum > 0
    ? Math.min(100, Math.max(0, resource.current / resource.maximum * 100))
    : 0;
  const roundedPercentage = Math.round(percentage);

  return (
    <article
      className={"ship-resource ship-resource--" + resource.key}
      role="meter"
      aria-label={resource.label}
      aria-valuemin={0}
      aria-valuemax={100}
      aria-valuenow={roundedPercentage}
    >
      <span className="ship-resource__label">{resource.label}</span>
      <div className="ship-resource__gauge">
        <svg viewBox="0 0 104 62" aria-hidden="true">
          <path
            className="ship-resource__arc-track"
            d="M 8 54 A 44 44 0 0 1 96 54"
            pathLength="100"
          />
          <path
            className="ship-resource__arc-value"
            d="M 8 54 A 44 44 0 0 1 96 54"
            pathLength="100"
            strokeDasharray="100"
            strokeDashoffset={100 - percentage}
          />
        </svg>
        <div className="ship-resource__reading">
          <resource.icon size={15} strokeWidth={1.8} aria-hidden="true" />
          <strong>{roundedPercentage}%</strong>
        </div>
      </div>
      <strong className="ship-resource__quantity">
        {format(resource.current)} / {format(resource.maximum)}
      </strong>
    </article>
  );
}

export function ShipResourceGrid({ ship }: { ship: Ship }) {
  const resources: ShipResource[] = [
    { key: "hull", label: "Integridad del casco", current: ship.hull_integrity, maximum: ship.max_hull, icon: Shield },
    { key: "fuel", label: "Combustible", current: ship.fuel, maximum: ship.max_fuel, icon: Fuel },
    { key: "food", label: "Alimento", current: ship.food, maximum: ship.max_food, icon: Utensils },
    { key: "water", label: "Agua", current: ship.water, maximum: ship.max_water, icon: Droplets },
  ];

  return (
    <section className="ship-resource-grid" aria-label="Recursos de la nave">
      {resources.map((resource) => (
        <ResourceGauge key={resource.key} resource={resource} />
      ))}
    </section>
  );
}
