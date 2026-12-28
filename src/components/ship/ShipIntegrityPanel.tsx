import { useEffect, useState } from "react";
import {
  Anchor,
  Candy,
  CandyOff,
  CircleCheckBig,
  LoaderCircle,
  Cog,
  Crosshair,
  FlaskConical,
  Leaf,
  Shield,
  SquareChevronsUp,
  SquareChevronsDown,
  Plus,
  RotateCcwSquare,
  Satellite,
  UserRoundPlus,
} from "lucide-react";
import type { LucideIcon } from "lucide-react";
import { formatDisplayNumber } from "../../lib/numberFormat";
import type { MdasModule, ModuleUpgrade, ShipFoodControls } from "./ShipLoadoutPanel";

export type ShipIntegrityModule = {
  id: string;
  module_code: string;
  family: string;
  name: string;
  generation: number;
  integrity: number;
  physical_volume_m3: number;
  cargo_capacity_m3: number;
  food_capacity?: number;
  liquid_capacity_l: number;
  crew_capacity?: number;
  upgrade_capacity: number;
  installed_upgrades: ModuleUpgrade[];
  available_upgrades: ModuleUpgrade[];
  accepted_fuel_types?: string[];
};

export type ShipStorageDetails = {
  cargo: { used_m3: number; capacity_m3: number };
  liquid_tanks: Array<{
    id: string;
    name: string;
    good_name: string | null;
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

function makeEntry(
  modules: ShipIntegrityModule[],
  key = modules[0].module_code + ":" + modules[0].family,
  name = modules[0].name,
): IntegrityEntry {
  return {
    key,
    name,
    modules,
    family: modules[0].family,
    integrity: modules.reduce((sum, module) => sum + module.integrity, 0) / modules.length,
  };
}

function buildEntries(
  modules: ShipIntegrityModule[],
  families: string[],
  storage: ShipStorageDetails,
): IntegrityEntry[] {
  const selected = modules.filter((module) => families.includes(module.family));
  const entries: IntegrityEntry[] = [];
  const roomGroups = new Map<string, ShipIntegrityModule[]>();
  const liquidGroups = new Map<string, ShipIntegrityModule[]>();
  const cargoModules = selected.filter((module) => module.family === "cargo_bay");

  for (const module of selected) {
    if (module.family === "room") {
      const group = roomGroups.get(module.module_code) ?? [];
      group.push(module);
      roomGroups.set(module.module_code, group);
    } else if (module.family === "liquid_tank") {
      const tank = storage.liquid_tanks.find((item) => item.id === module.id);
      if (!tank?.good_code) continue;
      const groupKey = "liquid_tank:" + tank.good_code;
      const group = liquidGroups.get(groupKey) ?? [];
      group.push(module);
      liquidGroups.set(groupKey, group);
    } else if (module.family !== "cargo_bay") {
      entries.push(makeEntry([module]));
    }
  }

  for (const [moduleCode, group] of roomGroups) {
    entries.push(makeEntry(group, "room:" + moduleCode));
  }

  if (cargoModules.length > 0) {
    entries.push(makeEntry(cargoModules, "storage:cargo_bay", "Contenedores"));
  }

  for (const [groupKey, group] of liquidGroups) {
    const firstTank = storage.liquid_tanks.find((tank) => tank.id === group[0].id);
    entries.push(makeEntry(group, groupKey, firstTank?.name ?? group[0].name));
  }

  return entries;
}

function ModuleUpgradeAction({
  module,
  canManageModules,
  installingUpgradeModuleId,
  removableModuleIds,
  onOpenUpgradeSelector,
  onRemoveModule,
}: {
  module: ShipIntegrityModule;
  canManageModules: boolean;
  installingUpgradeModuleId: string | null;
  removableModuleIds: string[];
  onOpenUpgradeSelector: (module: ShipIntegrityModule) => void;
  onRemoveModule: (moduleId: string) => void;
}) {
  const installed = module.installed_upgrades ?? [];
  const available = (module.available_upgrades ?? []).filter(
    (upgrade) => !installed.some((item) => item.good_code === upgrade.good_code),
  );
  const hasFreeSlot = module.upgrade_capacity > installed.length;
  const showInstallButton = installed.length === 0 || hasFreeSlot;
  const busy = installingUpgradeModuleId === module.id;
  const installDisabled = !canManageModules
    || !hasFreeSlot
    || available.length === 0
    || installingUpgradeModuleId !== null;
  return (
    <span className="ship-integrity__storage-module-action">
      {installed.length > 0 ? (
        <SquareChevronsUp className="is-installed" size={15} strokeWidth={1.7} aria-label="Actualización instalada" />
      ) : null}
      {showInstallButton ? (
        <button
          type="button"
          className="ship-integrity__upgrade-trigger"
          aria-label={"Actualizar " + module.name}
          aria-haspopup="dialog"
          title={!canManageModules
            ? "Disponible al acoplarse a un planeta"
            : !hasFreeSlot
              ? "Este módulo no admite actualizaciones"
              : available.length === 0
                ? "No hay actualizaciones compatibles en la bodega"
                : "Actualizar " + module.name}
          aria-busy={busy}
          disabled={installDisabled}
          onClick={() => onOpenUpgradeSelector(module)}
        >
          <Plus size={15} strokeWidth={1.9} aria-hidden="true" />
        </button>
      ) : null}
      {removableModuleIds.includes(module.id) ? (
        <button
          type="button"
          className="ship-integrity__uninstall"
          title={"Desinstalar " + module.name}
          aria-label={"Desinstalar " + module.name}
          onClick={() => onRemoveModule(module.id)}
        >
          <SquareChevronsDown size={15} strokeWidth={1.7} />
        </button>
      ) : null}
    </span>
  );
}

function StorageMeter({
  name,
  occupied,
  capacity,
  unit,
  modules,
  canManageModules,
  installingUpgradeModuleId,
  removableModuleIds,
  onOpenUpgradeSelector,
  onRemoveModule,
}: {
  name: string;
  occupied: number;
  capacity: number;
  unit: string;
  modules: ShipIntegrityModule[];
  canManageModules: boolean;
  installingUpgradeModuleId: string | null;
  removableModuleIds: string[];
  onOpenUpgradeSelector: (module: ShipIntegrityModule) => void;
  onRemoveModule: (moduleId: string) => void;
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
      {modules.length > 0 ? (
        <div className="ship-integrity__storage-upgrade">
          {modules.map((module) => (
            <ModuleUpgradeAction
              key={module.id}
              module={module}
              canManageModules={canManageModules}
              installingUpgradeModuleId={installingUpgradeModuleId}
              removableModuleIds={removableModuleIds}
              onOpenUpgradeSelector={onOpenUpgradeSelector}
              onRemoveModule={onRemoveModule}
            />
          ))}
        </div>
      ) : null}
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
  foodControls,
  mdasModules,
  onOpenFoodSelector,
  canManageModules,
  installingUpgradeModuleId,
  onOpenUpgradeSelector,
  removableModuleIds,
  onRemoveModule,
}: {
  entry: IntegrityEntry;
  storage: ShipStorageDetails;
  crew: ShipCrewBerth[];
  expanded: boolean;
  onToggle: () => void;
  onRefill?: () => void;
  refillDisabled?: boolean;
  refillBusy?: boolean;
  foodControls: ShipFoodControls | null;
  mdasModules: MdasModule[];
  onOpenFoodSelector: () => void;
  canManageModules: boolean;
  installingUpgradeModuleId: string | null;
  onOpenUpgradeSelector: (module: ShipIntegrityModule) => void;
  removableModuleIds: string[];
  onRemoveModule: (moduleId: string) => void;
}) {
  const current = Math.max(0, Math.min(100, entry.integrity));
  const isRoom = entry.family === "room";
  const isStorage = storageFamilies.includes(entry.family);
  const isVending = entry.family === "vending";
  const mdas = entry.family === "mdas"
    ? mdasModules.find((module) => module.id === entry.modules[0]?.id)
    : undefined;
  const mdasModuleBroken = entry.modules.some((module) => module.integrity <= 0);
  const foodCapacity = entry.modules.reduce((sum, module) => sum + (module.food_capacity ?? 0), 0);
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
          {mdas?.slots.length ? (
            <div className="ship-integrity__probes" aria-label="Sondas instaladas">
              {mdas.slots.map((slot, index) => {
                const probe = slot.instance;
                const broken = mdasModuleBroken
                  || probe.remaining_life_cycles <= 0
                  || probe.stop_reason === "life_exhausted";
                const state = broken
                  ? "broken"
                  : probe.status === "deployed"
                    ? probe.stop_reason ? "complete" : "working"
                    : probe.contents.length > 0 ? "loaded" : "stored";
                const stateLabel = state === "broken" ? "Rota"
                  : state === "working" ? "Desplegada · trabajando"
                    : state === "complete" ? "Desplegada · trabajo terminado"
                      : state === "loaded" ? "Recogida · con contenido" : "Recogida · vacía";
                return (
                  <span
                    className={"ship-integrity__probe is-" + state}
                    key={probe.id}
                    title={slot.probe_name + " · " + stateLabel}
                    aria-label={"Sonda " + (index + 1) + ": " + stateLabel}
                  >
                    <Satellite size={17} strokeWidth={1.7} />
                  </span>
                );
              })}
            </div>
          ) : null}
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
                    modules={entry.modules}
                    canManageModules={canManageModules}
                    installingUpgradeModuleId={installingUpgradeModuleId}
                    removableModuleIds={removableModuleIds}
                    onOpenUpgradeSelector={onOpenUpgradeSelector}
                    onRemoveModule={onRemoveModule}
                  />
              ) : (() => {
                const tanks = entry.modules.map((module) => ({
                  module,
                  tank: storage.liquid_tanks.find((item) => item.id === module.id),
                }));
                const occupied = tanks.reduce((sum, item) => sum + (item.tank?.quantity_l ?? 0), 0);
                const capacity = tanks.reduce(
                  (sum, item) => sum + (item.tank?.capacity_l ?? item.module.liquid_capacity_l),
                  0,
                );
                const firstTank = tanks[0]?.tank;
                return (
                  <StorageMeter
                    name={firstTank?.name ?? entry.name}
                    occupied={occupied}
                    capacity={capacity}
                    unit="L"
                    modules={entry.modules}
                    canManageModules={canManageModules}
                    installingUpgradeModuleId={installingUpgradeModuleId}
                    removableModuleIds={removableModuleIds}
                    onOpenUpgradeSelector={onOpenUpgradeSelector}
                    onRemoveModule={onRemoveModule}
                  />
                );
              })()}
            </div>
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
          {isVending ? (
            <>
              {foodControls?.mountedGoodCode ? (
                <StorageMeter
                  name={foodControls.mountedGoodName ?? foodControls.mountedGoodCode}
                  occupied={foodControls.mountedFoodUnits}
                  capacity={foodCapacity}
                  unit="UN"
                  modules={[]}
                  canManageModules={canManageModules}
                  installingUpgradeModuleId={installingUpgradeModuleId}
                  removableModuleIds={removableModuleIds}
                  onOpenUpgradeSelector={onOpenUpgradeSelector}
                  onRemoveModule={onRemoveModule}
                />
              ) : null}
              <div className="ship-integrity__food-controls">
                <button
                  type="button"
                  className="ship-integrity__food-reload"
                  aria-label="Recargar"
                  disabled={!foodControls?.mountedGoodCode || foodControls.busy || foodControls.current >= foodControls.maximum}
                  onClick={() => foodControls?.reload()}
                >
                  <RotateCcwSquare size={17} strokeWidth={1.7} aria-hidden="true" />
                </button>
                <button
                  type="button"
                  className={"ship-integrity__food-select" + (foodControls?.mountedGoodCode ? " is-mounted" : " is-empty")}
                  aria-label={foodControls?.mountedGoodCode ? "Gestionar reserva de alimentos" : "Montar alimento"}
                  title={foodControls?.mountedGoodCode ? "Gestionar reserva de alimentos" : "Montar alimento"}
                  onClick={onOpenFoodSelector}
                >
                  {foodControls?.mountedGoodCode ? <Candy size={13} strokeWidth={1.8} /> : <CandyOff size={13} strokeWidth={1.8} />}
                </button>
              </div>
            </>
          ) : null}
          {!isStorage ? (
            <div className="ship-integrity__upgrade-actions">
              {entry.modules.map((module) => (
                <ModuleUpgradeAction
                  key={module.id}
                  module={module}
                  canManageModules={canManageModules}
                  installingUpgradeModuleId={installingUpgradeModuleId}
                  removableModuleIds={removableModuleIds}
                  onOpenUpgradeSelector={onOpenUpgradeSelector}
                  onRemoveModule={onRemoveModule}
                />
              ))}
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
  onRefill,
  foodControls,
  mdasModules,
  removableModuleIds,
  onRemoveModule,
  canManageModules,
  onInstallModuleUpgrade,
}: {
  modules: ShipIntegrityModule[];
  storage: ShipStorageDetails;
  crew: ShipCrewBerth[];
  canRefillFuel: boolean;
  canRefillWater: boolean;
  onRefill: (resource: "fuel" | "water") => Promise<string>;
  foodControls: ShipFoodControls | null;
  mdasModules: MdasModule[];
  removableModuleIds: string[];
  onRemoveModule: (moduleId: string) => void;
  canManageModules: boolean;
  onInstallModuleUpgrade: (moduleId: string, upgradeCode: string) => Promise<string | null>;
}) {
  const groups = [
    buildEntries(modules, instanceFamilies, storage),
    buildEntries(modules, consumptionFamilies, storage),
    buildEntries(modules, storageFamilies, storage),
  ].filter((entries) => entries.length > 0);



  const [expandedEntryKey, setExpandedEntryKey] = useState<string | null>(null);
  const [foodSelectorOpen, setFoodSelectorOpen] = useState(false);
  const [upgradeSelectorModule, setUpgradeSelectorModule] = useState<ShipIntegrityModule | null>(null);
  const [installingUpgradeModuleId, setInstallingUpgradeModuleId] = useState<string | null>(null);
  const [upgradeInstallError, setUpgradeInstallError] = useState<string | null>(null);
  const [refillingResource, setRefillingResource] = useState<"fuel" | "water" | null>(null);

  async function refill(resource: "fuel" | "water") {
    if (refillingResource) return;
    setRefillingResource(resource);
    try {
      await onRefill(resource);
    } catch (refillError) {

    } finally {
      setRefillingResource(null);
    }
  }

  async function installSelectedUpgrade(upgrade: ModuleUpgrade) {
    if (!upgradeSelectorModule || installingUpgradeModuleId !== null) return;
    setInstallingUpgradeModuleId(upgradeSelectorModule.id);
    setUpgradeInstallError(null);
    try {
      const operationError = await onInstallModuleUpgrade(upgradeSelectorModule.id, upgrade.good_code);
      if (operationError) {
        setUpgradeInstallError(operationError);
      } else {
        setUpgradeSelectorModule(null);
      }
    } catch (error) {
      setUpgradeInstallError(error instanceof Error ? error.message : "No se pudo instalar la actualización.");
    } finally {
      setInstallingUpgradeModuleId(null);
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
                ? !canRefillFuel || !entry.modules.some((module) =>
                    storage.liquid_tanks.some((tank) => tank.functional_type === "fuel"
                      && tank.quantity_l > 0 && Boolean(tank.fuel_type)
                      && (module.accepted_fuel_types ?? []).includes(tank.fuel_type!)),
                  )
                : entry.family === "water_tank"
                  ? !canRefillWater || !storage.liquid_tanks.some((tank) =>
                      tank.functional_type === "water" && tank.good_code === "water" && tank.quantity_l > 0,
                    )
                  : true}
              refillBusy={Boolean(refillingResource)}
              foodControls={entry.family === "vending" ? foodControls : null}
              mdasModules={mdasModules}
              onOpenFoodSelector={() => setFoodSelectorOpen(true)}
              canManageModules={canManageModules}
              installingUpgradeModuleId={installingUpgradeModuleId}
              onOpenUpgradeSelector={(module) => {
                setUpgradeInstallError(null);
                setUpgradeSelectorModule(module);
              }}
              removableModuleIds={removableModuleIds}
              onRemoveModule={onRemoveModule}
            />
          ))}
        </div>
      ))}
      {foodSelectorOpen ? (
        <div className="ship-food-modal__backdrop" role="presentation" onMouseDown={(event) => { if (event.target === event.currentTarget) setFoodSelectorOpen(false); }}>
          <section className="ship-food-modal" role="dialog" aria-modal="true" aria-labelledby="ship-food-modal-title">
            <div className="ship-food-modal__heading crew-candidate__summary">
              <h3 id="ship-food-modal-title">Seleccione alimento</h3>
              <button type="button" aria-label="Cerrar" onClick={() => setFoodSelectorOpen(false)}><span aria-hidden="true">×</span></button>
            </div>
            <div className="ship-food-modal__list crew-hologram">
              {(foodControls?.options ?? []).map((item) => {
                const mounted = item.good_code === foodControls?.mountedGoodCode;
                const StatusIcon = mounted ? CircleCheckBig : LoaderCircle;
                return (
                  <button type="button" className={"ship-food-option" + (mounted ? " is-mounted" : "")} key={item.good_code}
                    disabled={!foodControls || foodControls.busy}
                    aria-label={mounted ? "Desmontar " + item.name : "Montar " + item.name}
                    onClick={() => {
                      if (!foodControls) return;
                      if (mounted) foodControls.unmount();
                      else foodControls.mount(item.good_code);
                    }}>
                    <span className="ship-food-option__status">
                      <StatusIcon size={15} strokeWidth={1.9} aria-hidden="true" />
                    </span>
                    <span className="ship-food-option__identity">
                      <strong>{item.name}</strong>
                      <small>{formatDisplayNumber(item.quantity)} {item.quantity_unit}</small>
                    </span>
                  </button>
                );
              })}
              {foodControls && foodControls.options.length === 0 ? (
                <p className="ship-loadout__empty">No hay alimentos disponibles en la bodega.</p>
              ) : null}
              {!foodControls ? <p className="ship-loadout__empty">Cargando alimentos…</p> : null}
            </div>
          </section>
        </div>
      ) : null}
      {upgradeSelectorModule ? (
        <div
          className="ship-upgrade-modal__backdrop"
          role="presentation"
          onMouseDown={(event) => {
            if (event.target === event.currentTarget && installingUpgradeModuleId === null) {
              setUpgradeSelectorModule(null);
              setUpgradeInstallError(null);
            }
          }}
        >
          <section className="ship-upgrade-modal" role="dialog" aria-modal="true" aria-labelledby="ship-upgrade-modal-title">
            <div className="ship-upgrade-modal__heading">
              <h3 id="ship-upgrade-modal-title">Actualizaciones</h3>
              <button
                type="button"
                aria-label="Cerrar"
                disabled={installingUpgradeModuleId !== null}
                onClick={() => {
                  setUpgradeSelectorModule(null);
                  setUpgradeInstallError(null);
                }}
              >
                <span aria-hidden="true">×</span>
              </button>
            </div>
            <div className="ship-upgrade-modal__list">
              {(upgradeSelectorModule.available_upgrades ?? [])
                .filter((upgrade) => !(upgradeSelectorModule.installed_upgrades ?? []).some((item) => item.good_code === upgrade.good_code))
                .map((upgrade) => (
                  <button
                    type="button"
                    className="ship-upgrade-option"
                    key={upgrade.good_code}
                    disabled={installingUpgradeModuleId !== null}
                    onClick={() => void installSelectedUpgrade(upgrade)}
                  >
                    <span className="ship-upgrade-option__identity">
                      <strong>{upgrade.name}</strong>
                      <span>{upgrade.description}</span>
                    </span>
                  </button>
                ))}
            </div>
            {upgradeInstallError ? <p className="ship-upgrade-modal__error" role="alert">{upgradeInstallError}</p> : null}
          </section>
        </div>
      ) : null}
    </section>
  );
}
