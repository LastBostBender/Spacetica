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
};

type IntegrityEntry = { key: string; name: string; integrity: number };

const instanceFamilies = ["cabin", "room", "bathroom", "cleaning", "mdas", "research", "fabrication"];
const consumptionFamilies = ["engine", "vending", "water_tank"];
const storageFamilies = ["cargo_bay", "liquid_tank"];

function buildEntries(modules: ShipIntegrityModule[], families: string[], aggregate = false): IntegrityEntry[] {
  const selected = modules.filter((module) => families.includes(module.family));
  if (!aggregate) return selected.map((module) => ({ key: module.id, name: module.name, integrity: module.integrity }));

  const grouped = new Map<string, ShipIntegrityModule[]>();
  for (const module of selected) {
    const group = grouped.get(module.family) ?? [];
    group.push(module);
    grouped.set(module.family, group);
  }
  return Array.from(grouped.entries()).map(([family, group]) => ({
    key: family,
    name: group[0].name,
    integrity: group.reduce((sum, module) => sum + module.integrity, 0) / group.length,
  }));
}

function IntegrityBar({ entry }: { entry: IntegrityEntry }) {
  const current = Math.max(0, Math.min(100, entry.integrity));
  return (
    <article className="ship-integrity__item" role="meter" aria-label={entry.name}
      aria-valuemin={0} aria-valuemax={100} aria-valuenow={Number(current.toFixed(2))}>
      <div className="ship-integrity__heading">
        <strong>{entry.name}</strong>
        <span>{formatDisplayNumber(current)} / 100</span>
      </div>
      <div className="ship-integrity__track"><span style={{ width: current + "%" }} /></div>
    </article>
  );
}

export function ShipIntegrityPanel({ modules }: { modules: ShipIntegrityModule[] }) {
  const groups = [
    buildEntries(modules, instanceFamilies),
    buildEntries(modules, consumptionFamilies),
    buildEntries(modules, storageFamilies, true),
  ].filter((entries) => entries.length > 0);

  return (
    <section className="ship-integrity" aria-label="Integridad de módulos">
      {groups.map((entries, index) => (
        <div className="ship-integrity__group" key={index}>
          {entries.map((entry) => <IntegrityBar key={entry.key} entry={entry} />)}
        </div>
      ))}
    </section>
  );
}