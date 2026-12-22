import { useEffect, useState } from "react";
import {
  Anchor,
  Cog,
  Crosshair,
  FlaskConical,
  Leaf,
  Shield,
  SquareChevronsUp,
  SquareDashedPlus,
  RotateCcwSquare,
  UserRoundPlus,
} from "lucide-react";
import type { LucideIcon } from "lucide-react";
import { formatDisplayNumber } from "../../lib/numberFormat";

export type ShipIntegrityModule = {
  id: string;
  module_code: string;
  family: string;
  name: string;
  generation: number;
  integrity: number;
  cargo_capacity_m3: number;
  liquid_capacity_l: number;
  crew_capacity?: number;
  installed_upgrade?: string | null;
  accepted_fuel_types?: string[];
};

export type ShipStorageDetails = {
  cargo: { used_m3: number; capacity_m3: number };
  liquid_tanks: Array<{
    id: string;
    name: string;
    capacity_l: number;
    quantity_l: number;
    free_l: number;
    good_code: string | null;
    functional_type: string | null;
    fuel_type: string | null;
  }>;
};

export type ShipCrewBerth = { class_code: string };

type IntegrityEntry = {
  key: string;
  name: string;
  modules: ShipIntegrityModule[];
  integrity: number;
  family: string;
};

const instanceFamilies = ["cabin", "room", "bathroom", "cleaning", "mdas", "research", "fabrication"];
const consumptionFamilies = ["engine", "vending", "water_tank"];
const storageFamilies = ["cargo_bay", "liquid_tank"];

const crewClassIcons: Record<string, LucideIcon> = {
  agriculture: Leaf,
  engineering: Cog,
  science: FlaskConical,
  warfare: Crosshair,
  defense: Shield,
};

function makeEntry(modules: ShipIntegrityModule[]): IntegrityEntry {
  const first = modules[0];
  return {
    key: first.module_code + ":" + first.family,
    name: first.name,
    modules,
    family: first.family,
    integrity: modules.reduce((sum, module) => sum + module.integrity, 0) / modules.length,
  };
}

function buildEntries(modules: ShipIntegrityModule[], families: string[]): IntegrityEntry[] {
  const selected = modules.filter((module) => families.includes(module.family));
  const entries: IntegrityEntry[] = [];
  const groupedFamilies = new Set(["room", ...storageFamilies]);

  for (const module of selected) {
    if (!groupedFamilies.has(module.family)) entries.push(makeEntry([module]));
  }

  const grouped = new Map<string, ShipIntegrityModule[]>();
  for (const module of selected) {
    if (!groupedFamilies.has(module.family)) continue;
    const group = grouped.get(module.module_code) ?? [];
    group.push(module);
    grouped.set(module.module_code, group);
  }

  for (const group of grouped.values()) entries.push(makeEntry(group));
  return entries;
}

function StorageMeter({
  name,
  occupied,
  capacity,
  unit,
  upgradeIcons,
}: {
  name: string;
  occupied: number;
  capacity: number;
  unit: string;
  upgradeIcons: LucideIcon[];
}) {
  const percentage = capacity > 0 ? Math.min(100, Math.max(0, occupied / capacity * 100)) : 0;
  return (
    <div className="ship-integrity__storage">
      <div className="ship-integrity__storage-heading">
        <strong>{name}</strong>
        <span>{formatDisplayNumber(occupied)} / {formatDisplayNumber(capacity)} {unit}</span>
      </div>
      <div className="ship-integrity__storage-track">
        <span style={{ width: percentage + "%" }} />
      </div>
      <div className="ship-integrity__storage-upgrade">
        {upgradeIcons.map((Icon, index) => <Icon key={index} size={15} strokeWidth={1.7} />)}
      </div>
    </div>
  );
}

function IntegrityBar({
  entry,
  storage,
  crew,
  expanded,
  onToggle,
  onRefill,
  refillDisabled,
  refillBusy,
  refillFeedback,
}: {
  entry: IntegrityEntry;
  storage: ShipStorageDetails;
  crew: ShipCrewBerth[];
  expanded: boolean;
  onToggle: () => void;
  onRefill?: () => void;
  refillDisabled?: boolean;
  refillBusy?: boolean;
  refillFeedback?: { message: string; error: boolean } | null;
}) {
  const current = Math.max(0, Math.min(100, entry.integrity));
  const hasUpgrade = entry.modules.some((module) => Boolean(module.installed_upgrade));
  const UpgradeIcon = hasUpgrade ? SquareChevronsUp : SquareDashedPlus;
  const isRoom = entry.family === "room";
  const isStorage = storageFamilies.includes(entry.family);
  const refillResource = entry.family === "engine" ? "fuel" : entry.family === "water_tank" ? "water" : null;
  const berthCapacity = entry.modules.reduce((sum, module) => sum + (module.crew_capacity ?? 0), 0);
  const freeBerths = Math.max(0, berthCapacity - 1 - crew.length);
  const roomSlots = isRoom
    ? [
        ...(berthCapacity > 0 ? [{ key: "captain", Icon: Anchor, available: false }] : []),
        ...crew.map((member, index) => ({
          key: "crew-" + index,
          Icon: crewClassIcons[member.class_code] ?? UserRoundPlus,
          available: false,
        })),
        ...Array.from({ length: freeBerths }, (_, index) => ({
          key: "free-" + index,
          Icon: UserRoundPlus,
          available: true,
        })),
      ]
    : [];

  return (
    <article className={"ship-integrity__item" + (expanded ? " is-expanded" : "")}>
      <button
        type="button"
        className="ship-integrity__toggle"
        aria-expanded={expanded}
        onClick={onToggle}
      >
        <span className="ship-integrity__heading">
          <strong>{entry.family === "cargo_bay" ? "Contenedores" : entry.family === "liquid_tank" ? "Depósitos" : entry.name}{entry.modules.length > 1 ? " × " + entry.modules.length : ""}</strong>
          <span>{formatDisplayNumber(current)} / 100</span>
        </span>
        <span className="ship-integrity__track">
          <span style={{ width: current + "%" }} />
        </span>
      </button>

      {expanded ? (
        <div className="ship-integrity__hologram">
          {isRoom ? (
            <div className="ship-integrity__berths" aria-label="Plazas de tripulación">
              {roomSlots.map(({ key, Icon, available }) => (
                <span
                  className={"ship-integrity__berth" + (available ? " is-available" : "")}
                  key={key}
                  title={available ? "Plaza disponible" : "Plaza ocupada"}
                >
                  <Icon size={15} strokeWidth={1.8} />
                </span>
              ))}
            </div>
          ) : null}

          {isStorage ? (
            <div className="ship-integrity__storage-list">
              {entry.family === "cargo_bay" ? (
                <StorageMeter
                  name={entry.name}
                  occupied={storage.cargo.used_m3}
                  capacity={storage.cargo.capacity_m3}
                  unit="m³"
                  upgradeIcons={entry.modules.map((module) => module.installed_upgrade ? SquareChevronsUp : SquareDashedPlus)}
                />
              ) : (
                entry.modules.map((module) => {
                  const tank = storage.liquid_tanks.find((item) => item.id === module.id);
                  const capacity = tank?.capacity_l ?? module.liquid_capacity_l;
                  const occupied = tank?.quantity_l ?? 0;
                  return (
                    <StorageMeter
                      key={module.id}
                      name={tank?.name ?? module.name}
                      occupied={occupied}
                      capacity={capacity}
                      unit="L"
                      upgradeIcons={[module.installed_upgrade ? SquareChevronsUp : SquareDashedPlus]}
                    />
                  );
                })
              )}
            </div>
          ) : null}

          {!isRoom && !isStorage ? (
            <p className="ship-integrity__description">
              {entry.modules.length > 1 ? entry.modules.length + " módulos instalados." : "Módulo instalado."}
            </p>
          ) : null}

          {refillResource && onRefill ? (
            <button
              type="button"
              className="ship-integrity__refill"
              title={refillResource === "fuel" ? "Recargar motor desde los depósitos compatibles" : "Recargar agua desde los depósitos de reserva"}
              aria-label={refillResource === "fuel" ? "Recargar combustible" : "Recargar agua"}
              aria-busy={Boolean(refillBusy)}
              disabled={Boolean(refillDisabled || refillBusy)}
              onClick={onRefill}
            >
              <RotateCcwSquare size={17} strokeWidth={1.7} />
            </button>
          ) : null}
          {refillFeedback && !refillDisabled ? (
            <p className={"ship-integrity__refill-feedback" + (refillFeedback.error ? " is-error" : "")} role={refillFeedback.error ? "alert" : "status"}>
              {refillFeedback.message}
            </p>
          ) : null}
          {!isStorage ? (
            <div className="ship-integrity__upgrade" title={hasUpgrade ? "Actualización instalada" : "Se puede agregar una actualización"}>
              <UpgradeIcon size={17} strokeWidth={1.7} />
            </div>
          ) : null}
        </div>
      ) : null}
    </article>
  );
}

export function ShipIntegrityPanel({
  modules,
  storage,
  crew,
  canRefillFuel,
  canRefillWater,
  fuelSpace,
  waterSpace,
  onRefill,
}: {
  modules: ShipIntegrityModule[];
  storage: ShipStorageDetails;
  crew: ShipCrewBerth[];
  canRefillFuel: boolean;
  canRefillWater: boolean;
  fuelSpace: number;
  waterSpace: number;
  onRefill: (resource: "fuel" | "water") => Promise<string>;
}) {
  const groups = [
    buildEntries(modules, instanceFamilies),
    buildEntries(modules, consumptionFamilies),
    buildEntries(modules, storageFamilies),
  ].filter((entries) => entries.length > 0);

  const [expandedEntryKey, setExpandedEntryKey] = useState<string | null>(null);
  const [refillingResource, setRefillingResource] = useState<"fuel" | "water" | null>(null);
  const [refillFeedback, setRefillFeedback] = useState<{ resource: "fuel" | "water"; message: string; error: boolean } | null>(null);

  useEffect(() => {
    if (refillFeedback?.resource === "fuel" && !canRefillFuel) setRefillFeedback(null);
    if (refillFeedback?.resource === "water" && !canRefillWater) setRefillFeedback(null);
  }, [refillFeedback, canRefillFuel, canRefillWater]);

  async function refill(resource: "fuel" | "water") {
    if (refillingResource) return;
    setRefillingResource(resource);
    setRefillFeedback(null);
    try {
      const message = await onRefill(resource);
      setRefillFeedback(message ? { resource, message, error: false } : null);
    } catch (refillError) {
      setRefillFeedback({
        resource,
        message: refillError instanceof Error ? refillError.message : "No se pudo completar la recarga.",
        error: true,
      });
    } finally {
      setRefillingResource(null);
    }
  }

  let crewOffset = 0;
  const crewByEntry = new Map<string, ShipCrewBerth[]>();
  for (const entry of groups.flat()) {
    if (entry.family !== "room") continue;
    const capacity = entry.modules.reduce((sum, module) => sum + (module.crew_capacity ?? 0), 0);
    const count = Math.max(0, capacity - 1);
    crewByEntry.set(entry.key, crew.slice(crewOffset, crewOffset + count));
    crewOffset += count;
  }

  return (
    <section className="ship-integrity" aria-label="Integridad de módulos">
      {groups.map((entries, index) => (
        <div className="ship-integrity__group" key={index}>
          {entries.map((entry) => (
            <IntegrityBar
              key={entry.key}
              entry={entry}
              storage={storage}
              crew={crewByEntry.get(entry.key) ?? []}
              expanded={expandedEntryKey === entry.key}
              onToggle={() => setExpandedEntryKey((current) => current === entry.key ? null : entry.key)}
              onRefill={entry.family === "engine"
                ? () => void refill("fuel")
                : entry.family === "water_tank" ? () => void refill("water") : undefined}
              refillDisabled={entry.family === "engine"
                ? !canRefillFuel || fuelSpace <= 0 || !entry.modules.some((module) =>
                    storage.liquid_tanks.some((tank) => tank.functional_type === "fuel"
                      && tank.quantity_l > 0 && Boolean(tank.fuel_type)
                      && (module.accepted_fuel_types ?? []).includes(tank.fuel_type!)),
                  )
                : entry.family === "water_tank"
                  ? !canRefillWater || waterSpace <= 0 || !storage.liquid_tanks.some((tank) =>
                      tank.functional_type === "water" && tank.good_code === "water" && tank.quantity_l > 0,
                    )
                  : true}
              refillBusy={Boolean(refillingResource)}
              refillFeedback={refillFeedback?.resource === (entry.family === "engine" ? "fuel" : entry.family === "water_tank" ? "water" : null)
                ? refillFeedback
                : null}
            />
          ))}
        </div>
      ))}
    </section>
  );
}
