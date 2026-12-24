import { Box, Droplets, Fuel, Shield, Utensils } from "lucide-react";
import type { LucideIcon } from "lucide-react";
import type { Ship } from "../../types/database";
import { formatDisplayNumber, formatDisplayPercentage } from "../../lib/numberFormat";
import { formatFuelQuantity, shipResourcePercentage, shipResourcePercentageValue } from "../../lib/shipResources";

type ShipResource = {
  key: "hull" | "fuel" | "food" | "water" | "volume";
  label: string;
  current: number;
  maximum: number;
  icon: LucideIcon;
  unit: string;
  displayQuantity?: string;
};

const format = formatDisplayNumber;
const gaugeTicks = Array.from({ length: 33 }, (_, index) => {
  const angle = Math.PI - (index / 32) * Math.PI;
  const outerRadius = 44;
  const innerRadius = 38;

  return {
    x1: 52 + Math.cos(angle) * outerRadius,
    y1: 54 - Math.sin(angle) * outerRadius,
    x2: 52 + Math.cos(angle) * innerRadius,
    y2: 54 - Math.sin(angle) * innerRadius,
  };
});

function ResourceGauge({ resource }: { resource: ShipResource }) {
  const percentage = shipResourcePercentage(resource.current, resource.maximum);
  const percentageValue = shipResourcePercentageValue(resource.current, resource.maximum);
  const formattedPercentage = formatDisplayPercentage(percentage);
  const activeTickCount = Math.round((percentage / 100) * gaugeTicks.length);

  return (
    <article
      className={"ship-resource ship-resource--" + resource.key}
      role="meter"
      aria-label={resource.label}
      aria-valuemin={0}
      aria-valuemax={100}
      aria-valuenow={percentageValue}
    >
      <span className="ship-resource__label">{resource.label}</span>
      <div className="ship-resource__gauge">
        <svg viewBox="0 0 104 62" aria-hidden="true">
          {gaugeTicks.map((tick, index) => (
            <line
              key={index}
              {...tick}
              className={index < activeTickCount
                ? "ship-resource__tick ship-resource__tick--active"
                : "ship-resource__tick"}
            />
          ))}
        </svg>
        <div className="ship-resource__reading">
          <resource.icon size={15} strokeWidth={1.8} aria-hidden="true" />
          <strong>{formattedPercentage}%</strong>
        </div>
      </div>
      <strong className="ship-resource__quantity">
        {resource.displayQuantity ?? `${format(resource.current)} / ${format(resource.maximum)} ${resource.unit}`}
      </strong>
    </article>
  );
}

export function ShipResourceGrid({ ship, occupiedVolumeM3 }: { ship: Ship; occupiedVolumeM3: number }) {
  const resources: ShipResource[] = [
    { key: "hull", label: "Integridad del casco", current: ship.hull_integrity, maximum: ship.max_hull, icon: Shield, unit: "IC" },
    {
      key: "fuel",
      label: "Combustible",
      current: ship.fuel,
      maximum: ship.max_fuel,
      icon: Fuel,
      unit: "L",
      displayQuantity: formatFuelQuantity(ship.fuel)
        + " / " + formatFuelQuantity(ship.max_fuel),
    },
    { key: "food", label: "Alimento", current: ship.food, maximum: ship.max_food, icon: Utensils, unit: "UN" },
    { key: "water", label: "Agua", current: ship.water, maximum: ship.max_water, icon: Droplets, unit: "L" },
    { key: "volume", label: "Volumen ocupado", current: occupiedVolumeM3, maximum: ship.hull_volume_m3, icon: Box, unit: "m³" },
  ];

  return (
    <section className="ship-resource-grid" aria-label="Recursos de la nave">
      {resources.map((resource) => (
        <ResourceGauge key={resource.key} resource={resource} />
      ))}
    </section>
  );
}
