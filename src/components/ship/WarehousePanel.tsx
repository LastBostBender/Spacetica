import { useEffect, useMemo, useState } from "react";
import { Box, Component, Package, Package2, SquareChevronsUp, Wrench } from "lucide-react";
import type { LucideIcon } from "lucide-react";
import { supabase } from "../../lib/supabase";
import { formatDisplayNumber } from "../../lib/numberFormat";
import type { WarehouseInventory } from "./ShipLoadoutPanel";
import type { ShipStorageDetails } from "./ShipIntegrityPanel";

type NodeOrigin = { branch: string; rank: number; node: number; kind: "raw" | "refined" };
type WarehouseCardItem = {
  id: string; name: string; quantity: number; unit: string; volumeM3: number;
  generation: number; branch: string | null; node: number | null;
  kind: "raw" | "refined" | "update" | "module"; Icon: LucideIcon;
  upgrades: string[];
  upgradeCapacity: number;
};

const nodeOrigins: Record<string, NodeOrigin> = {
  water: { branch: "agriculture", rank: 1, node: 0, kind: "raw" },
  freeze_dried_protein: { branch: "agriculture", rank: 1, node: 1, kind: "refined" },
  synthetic_pizza: { branch: "agriculture", rank: 1, node: 1, kind: "refined" },
  spatial_viscosity: { branch: "agriculture", rank: 1, node: 1, kind: "raw" },
  cobrelite_plate: { branch: "defense", rank: 1, node: 1, kind: "refined" },
  cobrelite_pipe: { branch: "engineering", rank: 1, node: 1, kind: "refined" },
  cobrelite_screw: { branch: "engineering", rank: 1, node: 1, kind: "refined" },
  engine_drip_retrofeeder: { branch: "engineering", rank: 1, node: 1, kind: "refined" },
  cobrelite_bar: { branch: "science", rank: 1, node: 1, kind: "refined" },
  copper_ore: { branch: "science", rank: 1, node: 1, kind: "raw" },
  petreoro: { branch: "science", rank: 1, node: 1, kind: "raw" },
  cobrelite_ammunition: { branch: "warfare", rank: 1, node: 1, kind: "refined" },
};

function quantityUnit(unit: string): string {
  if (unit === "unit") return "un";
  if (unit === "package") return "paq";
  return unit;
}

function isModuleUpdate(category: string, functionalType: string): boolean {
  const normalized = (category + " " + functionalType).toLowerCase();
  return normalized.includes("upgrade") || normalized.includes("update");
}

export function WarehousePanel({ inventory, tanks }: { inventory: WarehouseInventory | null; tanks: ShipStorageDetails["liquid_tanks"] }) {
  const [expandedItemId, setExpandedItemId] = useState<string | null>(null);
  const [generationByCode, setGenerationByCode] = useState<Record<string, number>>({});
  const [nameByCode, setNameByCode] = useState<Record<string, string>>({});

  const catalogCodes = useMemo(() => Array.from(new Set([
    ...(inventory?.cargoItems ?? []).map((item) => item.good_code),
    ...(inventory?.probeInventory ?? []).map((item) => item.probe_code),
    ...(inventory?.storedProbeInstances ?? []).map((item) => item.probe_code),
  ])).sort(), [inventory]);

  useEffect(() => {
    let active = true;
    if (catalogCodes.length === 0) {
      setGenerationByCode({});
      setNameByCode({});
      return () => { active = false; };
    }
    void supabase.from("goods").select("code,generation,name").in("code", catalogCodes).then(({ data, error }) => {
      if (!active) return;
      if (error || !data) {
        setGenerationByCode({});
        setNameByCode({});
        return;
      }
      setGenerationByCode(Object.fromEntries(data.map((item) => [item.code, Number(item.generation)])));
      setNameByCode(Object.fromEntries(data.map((item) => [item.code, item.name])));
    });
    return () => { active = false; };
  }, [catalogCodes]);

  const items = useMemo<WarehouseCardItem[]>(() => {
    if (!inventory) return [];
    const goods: WarehouseCardItem[] = inventory.cargoItems.map((item) => {
      const origin = nodeOrigins[item.good_code];
      const update = isModuleUpdate(item.category, item.functional_type);
      const kind = update ? "update" : origin?.kind ?? (
        item.category === "equipment" || item.category === "warfare" ? "refined" : "raw"
      );
      return {
        id: "good:" + item.good_code,
        name: nameByCode[item.good_code] ?? item.name,
        quantity: Number(item.quantity),
        unit: quantityUnit(item.quantity_unit),
        volumeM3: Number(item.total_volume_m3),
        generation: generationByCode[item.good_code] ?? origin?.rank ?? 1,
        branch: origin?.branch ?? item.branch ?? null,
        node: origin?.node ?? null,
        kind,
        upgrades: [],
        upgradeCapacity: 0,
        Icon: kind === "update" ? Box : kind === "refined" ? Package2 : Package,
      };
    });

    const probeGroups = new Map<string, { name: string; quantity: number; volumeM3: number }>();
    for (const item of inventory.probeInventory) {
      const current = probeGroups.get(item.probe_code) ?? { name: item.name, quantity: 0, volumeM3: 0 };
      current.quantity += Number(item.quantity);
      current.volumeM3 += Number(item.total_volume_m3);
      probeGroups.set(item.probe_code, current);
    }
    for (const probe of inventory.storedProbeInstances) {
      const current = probeGroups.get(probe.probe_code) ?? {
        name: probe.probe_name, quantity: 0, volumeM3: 0,
      };
      current.quantity += 1;
      current.volumeM3 += Number(probe.cargo_volume_m3);
      probeGroups.set(probe.probe_code, current);
    }
    const probes: WarehouseCardItem[] = Array.from(probeGroups.entries()).map(([code, item]) => ({
      id: "probe:" + code,
      name: item.name,
      quantity: item.quantity,
      unit: "sondas",
      volumeM3: item.volumeM3,
      generation: generationByCode[code] ?? 1,
      branch: "engineering",
      node: null,
      kind: "refined",
      upgrades: [],
      upgradeCapacity: 0,
      Icon: Package2,
    }));

    const groupedModules = new Map<string, typeof inventory.packagedModules>();
    for (const module of inventory.packagedModules) {
      const upgradeKey = (module.installed_upgrades ?? [])
        .map((upgrade) => upgrade.good_code)
        .sort()
        .join("|");
      const groupKey = module.module_code + "::" + upgradeKey;
      const group = groupedModules.get(groupKey) ?? [];
      group.push(module);
      groupedModules.set(groupKey, group);
    }
    const modules: WarehouseCardItem[] = Array.from(groupedModules.entries()).map(([groupKey, group]) => ({
      id: "module:" + groupKey,
      name: group[0].name,
      quantity: group.length,
      unit: "mód.",
      volumeM3: group.reduce((sum, module) => sum + Number(module.packaged_volume_m3), 0),
      generation: Number(group[0].generation) || 1,
      branch: null,
      node: null,
      kind: "module",
      upgrades: (group[0].installed_upgrades ?? []).map((upgrade) => upgrade.name),
      upgradeCapacity: Number(group[0].upgrade_capacity) || 0,
      Icon: Component,
    }));

    return [...goods, ...probes, ...modules].sort((a, b) => (
      a.generation - b.generation || (a.node ?? 0) - (b.node ?? 0) || a.name.localeCompare(b.name, "es")
    ));
  }, [inventory, generationByCode, nameByCode]);

  return (
    <section className="ship-warehouse" aria-label="Almacenes de la nave">
      <div className="ship-warehouse__column ship-warehouse__column--containers">
        <h2>Contenedores</h2>
        <div className="ship-warehouse__grid">
          {Array.from({ length: Math.ceil(items.length / 4) }, (_, rowIndex) => {
            const rowItems = items.slice(rowIndex * 4, rowIndex * 4 + 4);
            const expandedItem = rowItems.find((item) => item.id === expandedItemId) ?? null;
            return (
              <div className="ship-warehouse__row" key={rowItems[0]?.id ?? rowIndex}>
                <div className="ship-warehouse__item-row">
                  {rowItems.map((item) => {
                    const expanded = expandedItemId === item.id;
                    const Icon = item.Icon;
                    return (
                      <button
                        key={item.id}
                        type="button"
                        className={"ship-warehouse__item ship-warehouse__item--" + item.kind}
                        data-generation={item.generation}
                        data-branch={item.branch ?? "unassigned"}
                        data-node={item.node ?? 0}
                        aria-label={item.name + " · " + formatDisplayNumber(item.quantity) + " " + item.unit}
                        aria-expanded={expanded}
                        title={item.name}
                        onClick={() => setExpandedItemId((current) => current === item.id ? null : item.id)}
                      >
                        <Icon className="ship-warehouse__item-icon" size={22} strokeWidth={1.65} aria-hidden="true" />
                        {item.upgrades.length > 0 ? (
                          <SquareChevronsUp className="ship-warehouse__upgrade-indicator" size={12} strokeWidth={1.8} aria-hidden="true" />
                        ) : null}
                        <span className="ship-warehouse__quantity">{formatDisplayNumber(item.quantity)} {item.unit}</span>
                      </button>
                    );
                  })}
                </div>
                {expandedItem ? (
                  <div className="ship-warehouse__detail" role="status">
                    <strong>{expandedItem.name}</strong>
                    <span>• {formatDisplayNumber(expandedItem.quantity)} {expandedItem.unit}</span>
                    <span>• {formatDisplayNumber(expandedItem.volumeM3)} m³</span>
                    {expandedItem.upgradeCapacity > 0 ? (
                      <span
                        className="ship-warehouse__upgrade-slots"
                        aria-label={expandedItem.upgrades.length + " de " + expandedItem.upgradeCapacity + " plazas ocupadas"}
                      >
                        {Array.from({ length: expandedItem.upgradeCapacity }, (_, index) => (
                          {index < expandedItem.upgrades.length ? (
                            <SquareChevronsUp key={index} size={12} strokeWidth={1.8} className="is-installed" />
                          ) : (
                            <Wrench key={index} size={11} strokeWidth={1.8} />
                          )}
                        ))}
                      </span>
                    ) : null}
                    {expandedItem.upgrades.map((upgrade) => (
                      <span className="ship-warehouse__upgrade-detail" key={upgrade}>
                        <SquareChevronsUp size={11} strokeWidth={1.8} aria-hidden="true" /> {upgrade}
                      </span>
                    ))}
                  </div>
                ) : null}
              </div>
            );
          })}
        </div>
      </div>
      <div className="ship-warehouse__column ship-warehouse__column--tanks">
        <h2>Depósitos</h2>
        <div className="ship-warehouse__tanks">
          {Array.from(tanks.reduce((groups, tank) => {
            const quantity = Math.max(0, Number(tank.quantity_l) || 0);
            if (!tank.good_code || quantity <= 0.0005) return groups;
            const current = groups.get(tank.good_code);
            if (current) {
              current.quantity += quantity;
              current.capacity += Math.max(0, Number(tank.capacity_l) || 0);
            } else {
              groups.set(tank.good_code, {
                goodCode: tank.good_code,
                name: tank.good_name ?? tank.good_code.replaceAll("_", " "),
                functionalType: tank.functional_type,
                fuelType: tank.fuel_type,
                quantity,
                capacity: Math.max(0, Number(tank.capacity_l) || 0),
              });
            }
            return groups;
          }, new Map<string, { goodCode: string; name: string; functionalType: string | null; fuelType: string | null; quantity: number; capacity: number }>()).values()).map((tank) => {
            const level = tank.capacity > 0 ? Math.min(100, tank.quantity / tank.capacity * 100) : 0;
            const kind = tank.fuelType || tank.functionalType === "fuel"
              ? "fuel"
              : tank.goodCode === "water" || tank.functionalType === "water"
                ? "water"
                : "other";
            return (
              <div
                className={"ship-warehouse__tank ship-warehouse__tank--" + kind}
                key={tank.goodCode}
                role="img"
                aria-label={tank.name + ", " + formatDisplayNumber(tank.quantity) + " L de " + formatDisplayNumber(tank.capacity) + " L"}
                title={tank.name}
              >
                <div className="ship-warehouse__tank-fill" style={{ height: level + "%" }}>
                  <span className="ship-warehouse__tank-wave" aria-hidden="true" />
                </div>
                <div className="ship-warehouse__tank-reading">
                  <strong>{tank.name}</strong>
                  <span>{formatDisplayNumber(tank.quantity)} L</span>
                </div>
              </div>
            );
          })}
        </div>
      </div>
    </section>
  );
}
