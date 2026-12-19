import { useCallback, useEffect, useState } from "react";
import {
  Droplets,
  Fuel,
  HandTruck,
  Package,
  Rocket,
  Ship as ShipIcon,
  Sparkles,
  Utensils,
  Users,
  Warehouse,
  Wrench,
} from "lucide-react";
import type { LucideIcon } from "lucide-react";
import { supabase } from "../../lib/supabase";
import { backendErrorMessage } from "../../lib/backendErrors";

type ShipModule = {
  id: string;
  module_code: string;
  family: string;
  name: string;
  tier: string;
  physical_volume_m3: number;
  packaged_volume_m3: number;
  generation: number;
  cargo_capacity_m3: number;
  fuel_capacity: number;
  food_capacity: number;
  water_capacity: number;
  crew_capacity: number;
  accepted_fuel_types: string[];
};

type CargoItem = {
  good_code: string;
  name: string;
  branch: string;
  functional_type: string;
  quantity_unit: string;
  physical_state: string;
  bulk_density_kg_m3: number | null;
  fuel_type: string | null;
  fuel_units_per_item: number | null;
  category: string;
  food_units_per_item: number | null;
  water_units_per_item: number | null;
  quantity: number;
  cargo_volume_m3: number;
  total_volume_m3: number;
};

type Loadout = {
  physical: { hull_volume_m3: number; occupied_volume_m3: number; free_volume_m3: number };
  modules: ShipModule[];
  packaged_modules: ShipModule[];
  cargo: { capacity_m3: number; used_m3: number; free_m3: number; items: CargoItem[] };
  fuel: { current: number; maximum: number; fuel_type: string | null };
  food: { current: number; maximum: number };
  water: { current: number; maximum: number };
};

type UnpackFuelResult = {
  quantity_consumed: number;
  fuel_added: number;
  fuel: number;
  max_fuel: number;
};
type UnpackFoodResult = {
  quantity_consumed: number;
  food_added: number;
  food: number;
  max_food: number;
};
type UnpackWaterResult = {
  quantity_consumed: number;
  water_added: number;
  water: number;
  max_water: number;
};

const numberFormat = new Intl.NumberFormat("es-ES", { maximumFractionDigits: 2 });
const format = (value: number) => numberFormat.format(value);
const volumeNumberFormat = new Intl.NumberFormat("es-ES", { maximumFractionDigits: 6 });
const formatVolume = (value: number) => value > 0 && value < 0.01
  ? volumeNumberFormat.format(value)
  : format(value);
const formatInventoryQuantity = (value: number) => volumeNumberFormat.format(value);

function quantityUnitLabel(unit: string, quantity: number): string {
  if (unit === "kg") return "kg";
  if (unit === "L") return "L";
  if (unit === "package") return quantity === 1 ? "paquete" : "paquetes";
  return quantity === 1 ? "unidad" : "unidades";
}

const familyIcons: Record<string, LucideIcon> = {
  cabin: ShipIcon,
  engine: Fuel,
  room: Users,
  bathroom: Wrench,
  cleaning: Sparkles,
  vending: Utensils,
  water_tank: Droplets,
  cargo_bay: Warehouse,
};

function moduleCapacity(module: ShipModule): string | null {
  if (module.family === "engine") {
    const compatibleFuels = module.accepted_fuel_types
      .map((fuelType) => fuelType === "petreoro" ? "Petreoro" : fuelType)
      .join(", ");
    return "Depósito " + format(module.fuel_capacity) + " L"
      + (compatibleFuels ? " · " + compatibleFuels : "");
  }
  if (module.family === "cargo_bay") return format(module.cargo_capacity_m3) + " m³ de carga";
  if (module.family === "room") return module.crew_capacity + " tripulantes";
  if (module.family === "vending") return module.food_capacity + " unidades de alimento";
  if (module.family === "water_tank") return module.water_capacity + " L de agua";
  return null;
}

function moduleOperationErrorMessage(message: string): string {
  if (message.includes("SHIP_NOT_DOCKED_AT_PLANET")) return "Acopla la nave a un planeta para gestionar módulos.";
  if (message.includes("INSUFFICIENT_HULL_VOLUME")) return "El casco no dispone de volumen físico suficiente.";
  if (message.includes("INSUFFICIENT_CARGO_CAPACITY")) return "La bodega no tiene espacio suficiente para embalar el módulo.";
  if (message.includes("MODULE_RESOURCE_CAPACITY_IN_USE")) return "Reduce el contenido de los depósitos antes de retirar este módulo.";
  if (message.includes("MODULE_FAMILY_REQUIRED")) return "Debe permanecer al menos un módulo de este tipo instalado.";
  if (message.includes("ENGINE_ALREADY_INSTALLED")) return "Ya hay un motor instalado; utiliza la opción de reemplazo.";
  if (message.includes("INSUFFICIENT_ENGINE_FUEL_CAPACITY")) return "El nuevo motor no admite la reserva actual de combustible.";
  if (message.includes("FUEL_NOT_COMPATIBLE_WITH_ENGINE")) return "El nuevo motor no admite el combustible actual. Consume la reserva antes de reemplazarlo.";
  if (message.includes("SHIP_FUEL_TYPE_UNKNOWN")) return "No se puede determinar el tipo de combustible de la reserva actual.";
  if (message.includes("CARGO_BAY_RECOVERY_MODULE_AVAILABLE")) return "Instala primero la bodega de recuperación que ya está embalada.";
  if (message.includes("PACKAGED_MODULE_NOT_FOUND")) return "El módulo embalado ya no está en la bodega.";
  if (message.includes("INSTALLED_MODULE_NOT_FOUND")) return "El módulo ya no está instalado en la nave.";
  return "No se pudo completar la operación del módulo.";
}

function unpackErrorMessage(message: string): string {
  if (message.includes("SHIP_NOT_DOCKED_AT_PLANET")) return "Solo puedes transferir suministros estando acoplado a un planeta o durante un vuelo local activo.";
  if (message.includes("SHIP_NOT_IN_ACTIVE_LOCAL_FLIGHT")) return "El viaje ha terminado. Solo puedes transferir suministros durante un vuelo activo.";
  if (message.includes("SHIP_ON_INTERSTELLAR_CARRIER")) return "No se pueden transferir suministros durante un salto intersistémico.";
  if (message.includes("FUEL_NOT_COMPATIBLE_WITH_ENGINE")) return "El motor instalado no admite este combustible.";
  if (message.includes("FUEL_TYPE_MISMATCH")) return "No puedes mezclar tipos de combustible en el mismo depósito.";
  if (message.includes("SHIP_FUEL_TYPE_UNKNOWN")) return "No se puede determinar el tipo de combustible actual.";
  if (message.includes("INSUFFICIENT_ENGINE_FUEL_CAPACITY")) return "La cantidad supera el espacio libre del depósito.";
  if (message.includes("INSUFFICIENT_GOOD_INVENTORY")) return "No tienes suficiente cantidad en la bodega.";
  if (message.includes("GOOD_IS_NOT_A_FUEL")) return "Este bien no está clasificado como combustible.";
  if (message.includes("GOOD_IS_NOT_CONSUMABLE_FOOD")) return "Este producto no puede abastecer la expendedora.";
  if (message.includes("FOOD_MODULE_NOT_INSTALLED")) return "No hay una expendedora instalada.";
  if (message.includes("INSUFFICIENT_VENDING_FOOD_CAPACITY")) return "La cantidad supera el espacio libre de la expendedora.";
  if (message.includes("GOOD_IS_NOT_WATER")) return "Este artículo no está clasificado como agua.";
  if (message.includes("WATER_TANK_NOT_INSTALLED")) return "No hay un depósito de agua instalado.";
  if (message.includes("INSUFFICIENT_WATER_TANK_CAPACITY")) return "La cantidad supera el espacio libre del depósito de agua.";
  return "No se pudo transferir el recurso.";
}

export function ShipLoadoutPanel({
  canUnpack,
  canManageModules,
  onShipUpdated,
}: {
  canUnpack: boolean;
  canManageModules: boolean;
  onShipUpdated: () => void;
}) {
  const [loadout, setLoadout] = useState<Loadout | null>(null);
  const [loading, setLoading] = useState(true);
  const [busyGood, setBusyGood] = useState<string | null>(null);
  const [busyModule, setBusyModule] = useState<string | null>(null);
  const [busyModuleAction, setBusyModuleAction] = useState<"install" | "remove" | null>(null);
  const [quantities, setQuantities] = useState<Record<string, number>>({});
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [activeSection, setActiveSection] = useState<"modules" | "storage">("modules");

  const load = useCallback(async () => {
    setLoading(true);
    const { data, error: loadError } = await supabase.rpc("get_ship_loadout");
    if (loadError) {
      setLoadout(null);
      setError(backendErrorMessage(loadError, "No se pudo consultar la configuración de la nave."));
    } else {
      setLoadout(data as unknown as Loadout);
      setError(null);
    }
    setLoading(false);
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  async function installModule(module: ShipModule) {
    if (!canManageModules || busyModule !== null) return;
    setBusyModule(module.id);
    setBusyModuleAction("install");
    setError(null);
    setNotice(null);
    const { error: operationError } = await supabase.rpc("install_ship_module", {
      p_module_id: module.id,
    });
    if (operationError) {
      setError(backendErrorMessage(operationError, moduleOperationErrorMessage(operationError.message)));
      setBusyModule(null);
      setBusyModuleAction(null);
      return;
    }
    setNotice(module.name + " instalado.");
    await load();
    onShipUpdated();
    setBusyModule(null);
    setBusyModuleAction(null);
  }

  async function removeModule(module: ShipModule) {
    if (!canManageModules || busyModule !== null) return;
    setBusyModule(module.id);
    setBusyModuleAction("remove");
    setError(null);
    setNotice(null);
    const { error: operationError } = await supabase.rpc("remove_ship_module", {
      p_module_id: module.id,
    });
    if (operationError) {
      setError(backendErrorMessage(operationError, moduleOperationErrorMessage(operationError.message)));
      setBusyModule(null);
      setBusyModuleAction(null);
      return;
    }
    setNotice(module.name + " retirado y embalado en la bodega.");
    await load();
    onShipUpdated();
    setBusyModule(null);
    setBusyModuleAction(null);
  }

  async function unpack(item: CargoItem, quantity: number) {
    if (quantity <= 0 || busyGood) return;
    setBusyGood(item.good_code);
    setError(null);
    setNotice(null);
    const { data, error: unpackError } = await supabase.rpc("unpack_ship_fuel", {
      p_good_code: item.good_code,
      p_quantity: quantity,
    });

    if (unpackError) {
      setError(backendErrorMessage(unpackError, unpackErrorMessage(unpackError.message)));
    } else {
      const result = data as unknown as UnpackFuelResult & { error?: string };
      if (result.error) {
        setError(unpackErrorMessage(result.error));
        setBusyGood(null);
        return;
      }
      setNotice(
        format(result.quantity_consumed) + " L de " + item.name + " transferidos · +" + format(result.fuel_added) + " L",
      );
      await load();
      onShipUpdated();
    }
    setBusyGood(null);
  }

  async function unpackFood(item: CargoItem, quantity: number) {
    if (quantity <= 0 || busyGood) return;
    setBusyGood(item.good_code);
    setError(null);
    setNotice(null);
    const { data, error: unpackError } = await supabase.rpc("unpack_ship_food", {
      p_good_code: item.good_code,
      p_quantity: quantity,
    });

    if (unpackError) {
      setError(backendErrorMessage(unpackError, unpackErrorMessage(unpackError.message)));
    } else {
      const result = data as unknown as UnpackFoodResult & { error?: string };
      if (result.error) {
        setError(unpackErrorMessage(result.error));
        setBusyGood(null);
        return;
      }
      setNotice(
        result.quantity_consumed + " " + item.name + " transferida(s) · +" + format(result.food_added) + " UN",
      );
      await load();
      onShipUpdated();
    }
    setBusyGood(null);
  }


  async function unpackWater(item: CargoItem, quantity: number) {
    if (quantity <= 0 || busyGood) return;
    setBusyGood(item.good_code);
    setError(null);
    setNotice(null);
    const { data, error: unpackError } = await supabase.rpc("unpack_ship_water", {
      p_good_code: item.good_code,
      p_quantity: quantity,
    });

    if (unpackError) {
      setError(backendErrorMessage(unpackError, unpackErrorMessage(unpackError.message)));
    } else {
      const result = data as unknown as UnpackWaterResult & { error?: string };
      if (result.error) {
        setError(unpackErrorMessage(result.error));
        setBusyGood(null);
        return;
      }
      setNotice(
        format(result.quantity_consumed) + " L de " + item.name + " transferidos · +" + format(result.water_added) + " L",
      );
      await load();
      onShipUpdated();
    }
    setBusyGood(null);
  }

  if (loading && !loadout) {
    return <section className="ship-loadout"><p className="ship-loadout__state">Consultando módulos y bodega…</p></section>;
  }

  if (!loadout) {
    return (
      <section className="ship-loadout">
        <p className="ship-loadout__error" role="alert">{error ?? "No se pudo cargar la nave."}</p>
        <button type="button" className="ship-loadout__secondary" onClick={() => void load()}>Reintentar</button>
      </section>
    );
  }

  const occupiedPercent = loadout.physical.hull_volume_m3 > 0
    ? Math.min(100, (loadout.physical.occupied_volume_m3 / loadout.physical.hull_volume_m3) * 100)
    : 0;
  const engineFuelTypes = loadout.modules
    .filter((module) => module.family === "engine")
    .flatMap((module) => module.accepted_fuel_types);
  const installedFamilyCounts = loadout.modules.reduce<Record<string, number>>((counts, module) => {
    counts[module.family] = (counts[module.family] ?? 0) + 1;
    return counts;
  }, {});
  const installedEngines = loadout.modules.filter((module) => module.family === "engine");
  const installedCargoBayCount = installedFamilyCounts.cargo_bay ?? 0;
  const foodPercent = loadout.food.maximum > 0
    ? Math.min(100, loadout.food.current / loadout.food.maximum * 100)
    : 0;
  const waterPercent = loadout.water.maximum > 0
    ? Math.min(100, loadout.water.current / loadout.water.maximum * 100)
    : 0;

  return (
    <div className="ship-loadout">
      <div className="market-panel__filters" role="group" aria-label="Secciones del perfil de nave">
        <button
          type="button"
          className={"market-panel__filter" + (activeSection === "modules" ? " is-active" : "")}
          aria-label="Módulos de la nave"
          aria-pressed={activeSection === "modules"}
          title="Módulos de la nave"
          onClick={() => setActiveSection("modules")}
        >
          <Rocket size={19} strokeWidth={1.8} aria-hidden="true" />
        </button>
        <button
          type="button"
          className={"market-panel__filter" + (activeSection === "storage" ? " is-active" : "")}
          aria-label="Almacenamiento"
          aria-pressed={activeSection === "storage"}
          title="Almacenamiento"
          onClick={() => setActiveSection("storage")}
        >
          <HandTruck size={19} strokeWidth={1.8} aria-hidden="true" />
        </button>
      </div>

      {activeSection === "modules" ? (
        <section className="ship-loadout__section">
        <div className="ship-loadout__section-head">
          <div>
            <p className="ship-loadout__eyebrow">Volumen físico</p>
            <h3>Módulos de la nave</h3>
          </div>
          <strong>{format(loadout.physical.occupied_volume_m3)} / {format(loadout.physical.hull_volume_m3)} m³</strong>
        </div>
        <div className="ship-loadout__meter" aria-label="Volumen físico ocupado">
          <span style={{ width: occupiedPercent + "%" }} />
        </div>
        <p className="ship-loadout__free-space">{format(loadout.physical.free_volume_m3)} m³ libres</p>
        <div className="ship-loadout__modules">
          {loadout.modules.map((module) => {
            const Icon = familyIcons[module.family] ?? Package;
            const capacity = moduleCapacity(module);
            const familyCount = installedFamilyCounts[module.family] ?? 0;
            const canRemoveFamily = module.family === "cargo_bay" || familyCount > 1;
            const isLastCargoBay = module.family === "cargo_bay" && familyCount === 1;
            const usedAfterRemoval = isLastCargoBay
              ? loadout.cargo.used_m3
              : loadout.cargo.used_m3 + module.packaged_volume_m3;
            const cargoCapacityAfterRemoval = Math.max(0, loadout.cargo.capacity_m3 - module.cargo_capacity_m3);
            const fuelCapacityAfterRemoval = Math.max(1, loadout.fuel.maximum - module.fuel_capacity);
            const foodCapacityAfterRemoval = Math.max(1, loadout.food.maximum - module.food_capacity);
            const waterCapacityAfterRemoval = Math.max(1, loadout.water.maximum - module.water_capacity);
            const removalBlocker = !canManageModules
              ? "Disponible al acoplarse a un planeta."
              : usedAfterRemoval > cargoCapacityAfterRemoval + 0.000001
                ? "La bodega no conservaría espacio suficiente."
                : loadout.fuel.current > fuelCapacityAfterRemoval
                  ? "Reduce el combustible antes de retirar este módulo."
                  : loadout.food.current > foodCapacityAfterRemoval
                    ? "Reduce los alimentos antes de retirar este módulo."
                    : loadout.water.current > waterCapacityAfterRemoval
                      ? "Reduce el agua antes de retirar este módulo."
                      : null;
            return (
              <article className="ship-module" key={module.id}>
                <Icon size={16} strokeWidth={1.7} />
                <div>
                  <strong>{module.name}</strong>
                  <span>
                    {format(module.physical_volume_m3)} m³ instalados
                    {capacity ? " · " + capacity : ""}
                  </span>
                </div>
                {canRemoveFamily ? (
                  <div className="ship-module__actions">
                    <button
                      type="button"
                      className="ship-loadout__secondary"
                      disabled={Boolean(removalBlocker) || busyModule !== null}
                      onClick={() => void removeModule(module)}
                    >
                      {busyModule === module.id && busyModuleAction === "remove" ? "Retirando…" : "Retirar"}
                    </button>
                    {removalBlocker ? <span className="ship-loadout__muted">{removalBlocker}</span> : null}
                  </div>
                ) : null}
              </article>
            );
          })}
        </div>
      </section>
      ) : null}

      {activeSection === "storage" ? (
        <>
          <section className="ship-loadout__section ship-loadout__food-section">
        <div className="ship-loadout__section-head">
          <div>
            <p className="ship-loadout__eyebrow">Expendedora</p>
            <h3>Reserva de alimentos</h3>
          </div>
          <strong>{format(loadout.food.current)} / {format(loadout.food.maximum)} UN</strong>
        </div>
        <div className="ship-loadout__food-meter" aria-label="Alimentos almacenados">
          <span style={{ width: foodPercent + "%" }} />
        </div>
        <p className="ship-loadout__free-space">{format(Math.max(0, loadout.food.maximum - loadout.food.current))} UN libres</p>
      </section>
          <section className="ship-loadout__section ship-loadout__water-section">
        <div className="ship-loadout__section-head">
          <div>
            <p className="ship-loadout__eyebrow">Depósito</p>
            <h3>Reserva de agua</h3>
          </div>
          <strong>{format(loadout.water.current)} / {format(loadout.water.maximum)} L</strong>
        </div>
        <div className="ship-loadout__water-meter" aria-label="Agua almacenada">
          <span style={{ width: waterPercent + "%" }} />
        </div>
        <p className="ship-loadout__free-space">{format(Math.max(0, loadout.water.maximum - loadout.water.current))} L libres</p>
      </section>
          <section className="ship-loadout__section">
        <div className="ship-loadout__section-head">
          <div>
            <p className="ship-loadout__eyebrow">Almacenamiento</p>
            <h3>Bodega</h3>
          </div>
          <strong>{formatVolume(loadout.cargo.used_m3)} / {format(loadout.cargo.capacity_m3)} m³</strong>
        </div>
        <div className="ship-loadout__cargo-meter" aria-label="Capacidad de carga ocupada">
          <span style={{ width: (loadout.cargo.capacity_m3 > 0 ? Math.min(100, loadout.cargo.used_m3 / loadout.cargo.capacity_m3 * 100) : 0) + "%" }} />
        </div>
        {loadout.packaged_modules.length > 0 ? (
          <section className="ship-loadout__packaged-modules">
            <div className="ship-loadout__section-head">
              <div>
                <p className="ship-loadout__eyebrow">Módulos sin ensamblar</p>
                <h3>Embalados en bodega</h3>
              </div>
              <strong>{loadout.packaged_modules.length}</strong>
            </div>
            <div className="ship-loadout__modules">
              {loadout.packaged_modules.map((module) => {
                const Icon = familyIcons[module.family] ?? Package;
                const replacingEngine = module.family === "engine" && installedEngines.length > 0;
                const oldEnginePhysical = installedEngines.reduce((total, engine) => total + engine.physical_volume_m3, 0);
                const oldEnginePackaged = installedEngines.reduce((total, engine) => total + engine.packaged_volume_m3, 0);
                const isRecoveryBay = module.family === "cargo_bay" && installedCargoBayCount === 0;
                const hasHullSpace = loadout.physical.free_volume_m3
                  + (replacingEngine ? oldEnginePhysical : 0)
                  + 0.000001 >= module.physical_volume_m3;
                const usedAfterInstall = isRecoveryBay
                  ? loadout.cargo.used_m3
                  : loadout.cargo.used_m3 - module.packaged_volume_m3
                    + (replacingEngine ? oldEnginePackaged : 0);
                const cargoCapacityAfterInstall = loadout.cargo.capacity_m3 + module.cargo_capacity_m3;
                const hasCargoSpace = usedAfterInstall <= cargoCapacityAfterInstall + 0.000001;
                const hasFuelCapacity = module.family !== "engine"
                  || loadout.fuel.current <= module.fuel_capacity + 0.000001;
                const hasFuelCompatibility = module.family !== "engine"
                  || loadout.fuel.current <= 0
                  || (loadout.fuel.fuel_type !== null
                    && module.accepted_fuel_types.includes(loadout.fuel.fuel_type));
                const installBlocker = !canManageModules
                  ? "Disponible al acoplarse a un planeta."
                  : !hasHullSpace
                    ? "Volumen físico insuficiente en el casco."
                    : !hasCargoSpace
                      ? "La bodega no tendría espacio para embalar el módulo sustituido."
                      : !hasFuelCompatibility
                        ? "El motor no admite el combustible actual. Consume la reserva antes de reemplazarlo."
                        : !hasFuelCapacity
                          ? "La reserva supera la capacidad del nuevo motor."
                          : null;
                return (
                  <article className="ship-module ship-module--packaged" key={module.id}>
                    <Icon size={16} strokeWidth={1.7} />
                    <div>
                      <strong>{module.name}</strong>
                      <span>
                        {isRecoveryBay
                          ? "Bodega de recuperación · "
                          : format(module.packaged_volume_m3) + " m³ embalados · "}
                        {format(module.physical_volume_m3)} m³ instalados
                      </span>
                    </div>
                    <div className="ship-module__actions">
                      <button
                        type="button"
                        className="ship-loadout__secondary"
                        disabled={!canManageModules || Boolean(installBlocker) || busyModule !== null}
                        onClick={() => void installModule(module)}
                      >
                        {busyModule === module.id && busyModuleAction === "install"
                          ? "Instalando…"
                          : replacingEngine ? "Reemplazar" : "Instalar"}
                      </button>
                      {installBlocker ? <span className="ship-loadout__muted">{installBlocker}</span> : null}
                    </div>
                  </article>
                );
              })}
            </div>
          </section>
        ) : null}
        {loadout.cargo.items.length === 0 && loadout.packaged_modules.length === 0 ? (
          <p className="ship-loadout__empty">La bodega está vacía.</p>
        ) : (
          <div className="ship-loadout__items">
            {loadout.cargo.items.map((item) => {
              const isFuel = item.functional_type === "fuel" && item.fuel_type !== null && item.fuel_units_per_item !== null;
              const isFood = item.category === "food" && item.food_units_per_item !== null;
              const isFoodIngredient = item.category === "food" && item.food_units_per_item === null;
              const isWater = item.functional_type === "water" && item.water_units_per_item !== null;
              const compatible = isFuel && engineFuelTypes.includes(item.fuel_type as string);
              const freeFuel = Math.max(0, loadout.fuel.maximum - loadout.fuel.current);
              const maxByTank = isFuel
                ? Math.max(0, (freeFuel + 0.000001) / (item.fuel_units_per_item as number))
                : 0;
              const maxFuelTransfer = Math.min(item.quantity, maxByTank);
              const selectedFuelQuantity = maxFuelTransfer > 0
                ? Math.min(maxFuelTransfer, Math.max(0.001, quantities[item.good_code] ?? Math.min(1, maxFuelTransfer)))
                : 0;
              const freeFood = Math.max(0, loadout.food.maximum - loadout.food.current);
              const maxByVending = isFood
                ? Math.floor((freeFood + 0.000001) / (item.food_units_per_item as number))
                : 0;
              const maxFoodTransfer = Math.min(item.quantity, maxByVending);
              const selectedFoodQuantity = maxFoodTransfer > 0
                ? Math.min(maxFoodTransfer, Math.max(1, quantities[item.good_code] ?? 1))
                : 0;
              const freeWater = Math.max(0, loadout.water.maximum - loadout.water.current);
              const maxByWaterTank = isWater
                ? Math.max(0, (freeWater + 0.000001) / (item.water_units_per_item as number))
                : 0;
              const maxWaterTransfer = Math.min(item.quantity, maxByWaterTank);
              const selectedWaterQuantity = maxWaterTransfer > 0
                ? Math.min(maxWaterTransfer, Math.max(0.001, quantities[item.good_code] ?? Math.min(1, maxWaterTransfer)))
                : 0;

              return (
                <article className="ship-cargo-item" key={item.good_code}>
                  <div className="ship-cargo-item__main">
                    <div>
                      <strong>{item.name}</strong>
                      <span>{formatInventoryQuantity(item.quantity)} {quantityUnitLabel(item.quantity_unit, item.quantity)} · {formatVolume(item.total_volume_m3)} m³ de carga</span>
                    </div>
                    {isFuel ? <span className="ship-cargo-item__tag">Combustible</span> : null}
                    {isFood ? <span className="ship-cargo-item__tag ship-cargo-item__tag--food">Alimento</span> : null}
                    {isFoodIngredient ? <span className="ship-cargo-item__tag ship-cargo-item__tag--food">Ingrediente</span> : null}
                    {isWater ? <span className="ship-cargo-item__tag ship-cargo-item__tag--water">Agua</span> : null}
                  </div>
                  {isFuel ? (
                    <div className="ship-cargo-item__transfer">
                      <div className="ship-cargo-item__fuel-value">
                        <Fuel size={14} />
                        <span>{format(item.fuel_units_per_item as number)} L por L</span>
                      </div>
                      {!compatible ? (
                        <span className="ship-loadout__muted">No compatible con el motor instalado.</span>
                      ) : maxFuelTransfer <= 0 ? (
                        <span className="ship-loadout__muted">Depósito lleno.</span>
                      ) : (
                        <div className="ship-cargo-item__controls">
                          <label>
                            <span>Litros</span>
                            <input
                              type="number"
                              min={0.001}
                              max={maxFuelTransfer}
                              step={0.001}
                              value={selectedFuelQuantity}
                              disabled={!canUnpack || busyGood !== null}
                              onChange={(event) => setQuantities((current) => ({
                                ...current,
                                [item.good_code]: Math.max(0, Number(event.target.value) || 0),
                              }))}
                            />
                          </label>
                          <button
                            type="button"
                            disabled={!canUnpack || busyGood !== null || selectedFuelQuantity <= 0}
                            onClick={() => void unpack(item, selectedFuelQuantity)}
                          >
                            {busyGood === item.good_code ? "Transfiriendo…" : "Transferir"}
                          </button>
                        </div>
                      )}
                      {!canUnpack ? <span className="ship-loadout__muted">Disponible al acoplarse a un planeta.</span> : null}
                    </div>
                  ) : null}
                  {isFood ? (
                    <div className="ship-cargo-item__transfer">
                      <div className="ship-cargo-item__food-value">
                        <Utensils size={14} />
                        <span>{format(item.food_units_per_item as number)} UN por unidad</span>
                      </div>
                      {maxFoodTransfer <= 0 ? (
                        <span className="ship-loadout__muted">Capacidad insuficiente en la expendedora.</span>
                      ) : (
                        <div className="ship-cargo-item__controls">
                          <label>
                            <span>Unidades</span>
                            <input
                              type="number"
                              min={1}
                              max={maxFoodTransfer}
                              step={1}
                              value={selectedFoodQuantity}
                              disabled={!canUnpack || busyGood !== null}
                              onChange={(event) => setQuantities((current) => ({
                                ...current,
                                [item.good_code]: Math.max(1, Number(event.target.value) || 1),
                              }))}
                            />
                          </label>
                          <button
                            type="button"
                            disabled={!canUnpack || busyGood !== null || selectedFoodQuantity <= 0}
                            onClick={() => void unpackFood(item, selectedFoodQuantity)}
                          >
                            {busyGood === item.good_code ? "Transfiriendo…" : "Abastecer"}
                          </button>
                        </div>
                      )}
                      {!canUnpack ? <span className="ship-loadout__muted">Disponible al acoplarse a un planeta.</span> : null}
                    </div>
                  ) : null}
                  {isFoodIngredient ? <p className="ship-loadout__muted">Ingrediente para elaboración en taller.</p> : null}

                  {isWater ? (
                    <div className="ship-cargo-item__transfer">
                      <div className="ship-cargo-item__water-value">
                        <Droplets size={14} />
                        <span>{format(item.water_units_per_item as number)} L por L</span>
                      </div>
                      {maxWaterTransfer <= 0 ? (
                        <span className="ship-loadout__muted">Capacidad insuficiente en el depósito.</span>
                      ) : (
                        <div className="ship-cargo-item__controls">
                          <label>
                            <span>Litros</span>
                            <input
                              type="number"
                              min={0.001}
                              max={maxWaterTransfer}
                              step={0.001}
                              value={selectedWaterQuantity}
                              disabled={!canUnpack || busyGood !== null}
                              onChange={(event) => setQuantities((current) => ({
                                ...current,
                                [item.good_code]: Math.max(0, Number(event.target.value) || 0),
                              }))}
                            />
                          </label>
                          <button
                            type="button"
                            disabled={!canUnpack || busyGood !== null || selectedWaterQuantity <= 0}
                            onClick={() => void unpackWater(item, selectedWaterQuantity)}
                          >
                            {busyGood === item.good_code ? "Transfiriendo…" : "Transferir"}
                          </button>
                        </div>
                      )}
                      {!canUnpack ? <span className="ship-loadout__muted">Disponible al acoplarse a un planeta.</span> : null}
                    </div>
                  ) : null}
                </article>
              );
            })}
          </div>
        )}
      </section>
        </>
      ) : null}

      {error ? <p className="ship-loadout__error" role="alert">{error}</p> : null}
      {notice ? <p className="ship-loadout__notice" role="status">{notice}</p> : null}
    </div>
  );
}
