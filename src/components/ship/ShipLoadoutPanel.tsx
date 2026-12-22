import { useCallback, useEffect, useRef, useState } from "react";
import {
  Candy,
  CandyOff,
  Droplets,
  Fuel,
  HandTruck,
  Package,
  FlaskConical,
  Anvil,
  Radar,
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
import { formatDisplayNumber } from "../../lib/numberFormat";

type ShipModule = {
  id: string;
  integrity: number;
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
  liquid_capacity_l: number;
  crew_capacity: number;
  accepted_fuel_types: string[];
  probe_capacity: number;
  supported_probe_types: string[];
};

type ProbeInventoryItem = {
  probe_code: string;
  name: string;
  probe_type: string;
  quantity: number;
  cargo_volume_m3: number;
  total_volume_m3: number;
};

type ProbePayloadItem = {
  good_code: string;
  name: string;
  quantity: number;
  quantity_unit: string;
  volume_m3: number;
};

type ProbeInstanceSummary = {
  id: string;
  probe_code: string;
  probe_name: string;
  probe_type: string;
  cargo_volume_m3: number;
  status: "integrated" | "deployed" | "stored";
  remaining_life_cycles: number;
  life_capacity_cycles: number;
  cycles_completed: number;
  capacity_m3: number;
  used_capacity_m3: number;
  free_capacity_m3: number;
  stop_reason: "capacity_full" | "life_exhausted" | "planned_cycles_complete" | null;
  deployed_ring_index: number | null;
  deployed_system_x: number | null;
  deployed_system_y: number | null;
  deployed_system_z: number | null;
  deployed_planet_number: number | null;
  deployed_planet_name: string | null;
  deployed_coordinate: string | null;
  deployment_cycles_planned: number | null;
  deployment_cycles_completed: number;
  deployed_at: string | null;
  next_cycle_at: string | null;
  contents: ProbePayloadItem[];
};

type MdasSlot = {
  slot_number: number;
  probe_code: string;
  probe_name: string;
  probe_type: string;
  cargo_volume_m3: number;
  instance: ProbeInstanceSummary;
};

type MdasModule = {
  id: string;
  module_code: string;
  name: string;
  probe_capacity: number;
  supported_probe_types: string[];
  slots: MdasSlot[];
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
  category: string;
  food_units_per_item: number | null;
  water_units_per_item: number | null;
  quantity: number;
  cargo_volume_m3: number;
  total_volume_m3: number;
};

type LiquidTank = {
  id: string;
  module_code: string;
  name: string;
  capacity_l: number;
  good_code: string | null;
  good_name: string | null;
  functional_type: string | null;
  fuel_type: string | null;
  quantity_unit: string | null;
  quantity_l: number;
  free_l: number;
};

type Loadout = {
  physical: { hull_volume_m3: number; occupied_volume_m3: number; free_volume_m3: number };
  modules: ShipModule[];
  packaged_modules: ShipModule[];
  liquid_tanks: LiquidTank[];
  probe_inventory: ProbeInventoryItem[];
  stored_probe_instances: ProbeInstanceSummary[];
  mdas_modules: MdasModule[];
  cargo: { capacity_m3: number; used_m3: number; free_m3: number; items: CargoItem[] };
  fuel: { current: number; maximum: number; fuel_type: string | null };
  food: { current: number; maximum: number };
  food_storage: {
    legacy_food_units: number;
    mounted_good_code: string | null;
    mounted_good_name: string | null;
    mounted_item_quantity: number;
    mounted_food_units: number;
    auto_priority: number | null;
  };
  water: { current: number; maximum: number };
};

type FoodOperationResult = {
  error?: string;
  good_code?: string;
  quantity_loaded?: number;
  quantity_returned?: number;
  previous_quantity_returned?: number;
  food_added?: number;
  food?: number;
  max_food?: number;
};

export type ShipRefillResource = "fuel" | "water";
export type ShipRefillAvailability = { fuel: boolean; water: boolean };

const format = formatDisplayNumber;
const volumeNumberFormat = new Intl.NumberFormat("es-ES", { maximumFractionDigits: 6 });
const formatVolume = (value: number) => value > 0 && value < 0.01
  ? volumeNumberFormat.format(value)
  : format(value);
const formatInventoryQuantity = formatDisplayNumber;
const formatLitres = formatDisplayNumber;

function probeTypeLabel(type: string): string {
  if (type === "analysis") return "Análisis";
  return type.replaceAll("_", " ");
}

function quantityUnitLabel(unit: string): string {
  if (unit === "kg") return "kg";
  if (unit === "L") return "L";
  if (unit === "package") return "paq.";
  return "U";
}

const familyIcons: Record<string, LucideIcon> = {
  cabin: ShipIcon,
  engine: Fuel,
  room: Users,
  bathroom: Wrench,
  cleaning: Sparkles,
  vending: Utensils,
  water_tank: Droplets,
  liquid_tank: Droplets,
  cargo_bay: Warehouse,
  mdas: Radar,
  research: FlaskConical,
  fabrication: Anvil,
};

function moduleCapacity(module: ShipModule): string | null {
  if (module.family === "engine") {
    const compatibleFuels = module.accepted_fuel_types
      .map((fuelType) => fuelType === "petreoro" ? "Petreoro" : fuelType)
      .join(", ");
    return "Capacidad de combustible " + format(module.fuel_capacity) + " L"
      + (compatibleFuels ? " · " + compatibleFuels : "");
  }
  if (module.family === "cargo_bay") return format(module.cargo_capacity_m3) + " m³ de carga";
  if (module.family === "room") return module.crew_capacity + " tripulantes";
  if (module.family === "vending") return module.food_capacity + " unidades de alimento";
  if (module.family === "water_tank") return module.water_capacity + " L de agua";
  if (module.family === "liquid_tank") return format(module.liquid_capacity_l) + " L · un solo líquido";
  if (module.family === "mdas") return "Hasta " + module.probe_capacity + " sondas";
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
  if (message.includes("INSUFFICIENT_CARGO_CAPACITY")) return "No hay espacio libre en la bodega para devolver el alimento desmontado.";
  if (message.includes("GOOD_IS_NOT_A_FUEL")) return "Este bien no está clasificado como combustible.";
  if (message.includes("GOOD_IS_NOT_CONSUMABLE_FOOD")) return "Este producto no puede abastecer la expendedora.";
  if (message.includes("FOOD_MODULE_NOT_INSTALLED")) return "No hay una expendedora instalada.";
  if (message.includes("INSUFFICIENT_VENDING_FOOD_CAPACITY")) return "La cantidad supera el espacio libre de la expendedora.";
  if (message.includes("FOOD_PRODUCT_ALREADY_MOUNTED")) return "Desmonta primero el alimento actual para cambiarlo.";
  if (message.includes("NO_MOUNTED_FOOD_PRODUCT")) return "No hay un producto alimentario montado.";
  if (message.includes("GOOD_IS_NOT_WATER")) return "Este artículo no está clasificado como agua.";
  if (message.includes("WATER_TANK_NOT_INSTALLED")) return "No hay un depósito de agua instalado.";
  if (message.includes("INSUFFICIENT_WATER_TANK_CAPACITY")) return "La cantidad supera el espacio libre del depósito de agua.";
  if (message.includes("LIQUID_TANK_NOT_INSTALLED")) return "El tanque ya no está instalado.";
  if (message.includes("GOOD_IS_NOT_A_LIQUID")) return "El tanque solo admite bienes líquidos.";
  if (message.includes("TANK_CONTAINS_DIFFERENT_LIQUID")) return "Vacía el tanque antes de introducir otro líquido.";
  if (message.includes("INSUFFICIENT_LIQUID_TANK_CAPACITY")) return "La cantidad supera la capacidad libre del tanque.";
  if (message.includes("INSUFFICIENT_TANK_LIQUID")) return "El tanque no contiene esa cantidad.";
  if (message.includes("TANK_CONTENT_IS_NOT_FUEL")) return "El contenido del tanque no es un combustible.";
  if (message.includes("TANK_CONTENT_IS_NOT_WATER")) return "El contenido del tanque no es agua.";
  if (message.includes("INVALID_LIQUID_QUANTITY")) return "Introduce una cantidad válida en litros.";
  return "No se pudo transferir el recurso.";
}

function probeErrorMessage(message: string): string {
  if (message.includes("MDAS_NOT_INSTALLED")) return "No hay un MDAS instalado en la nave.";
  if (message.includes("MDAS_PROBE_TYPE_UNSUPPORTED")) return "El MDAS instalado no admite este tipo de sonda.";
  if (message.includes("MDAS_CAPACITY_EXCEEDED")) return "No hay posiciones libres suficientes en el MDAS.";
  if (message.includes("INSUFFICIENT_PROBE_INVENTORY")) return "No hay suficientes sondas en el almacenamiento.";
  if (message.includes("PROBE_NOT_AVAILABLE")) return "Esta sonda no está disponible para integración.";
  if (message.includes("PROBE_NOT_IN_COMPATIBLE_MDAS")) return "La sonda no está integrada en un MDAS compatible.";
  if (message.includes("PROBE_LIFE_EXHAUSTED")) return "La vida útil de esta sonda se ha agotado.";
  if (message.includes("PROBE_MUST_BE_UNLOADED_BEFORE_DEPLOYMENT")) return "Descarga los recursos antes de volver a desplegar la sonda.";
  if (message.includes("NO_DISCOVERABLE_RESOURCES_AT_COORDINATE")) return "Este anillo aún no tiene recursos configurados para el análisis de sondas.";
  if (message.includes("PROBE_DEPLOYMENT_REQUIRES_INTERPLANETARY_COORDINATE")) return "La sonda solo puede lanzarse desde una coordenada interplanetaria estable.";
  if (message.includes("INVALID_PROBE_CYCLE_COUNT")) return "Selecciona una cantidad de ciclos válida.";
  if (message.includes("PROBE_MUST_BE_RECOVERED_AT_DEPLOYMENT_COORDINATE")) return "Debes regresar a la coordenada de despliegue para recuperar la sonda.";
  if (message.includes("PROBE_NOT_DEPLOYED")) return "La sonda no está desplegada.";
  if (message.includes("PROBE_MUST_BE_RECOVERED_BEFORE_UNLOADING")) return "Recupera la sonda antes de descargar sus recursos.";
  if (message.includes("PROBE_DEPLOYED_CANNOT_REMOVE_MDAS")) return "Recupera las sondas desplegadas antes de retirar el MDAS.";
  if (message.includes("PROBE_SPECIFICATION_MISSING")) return "Esta sonda aún no tiene una especificación operativa.";
  if (message.includes("INVALID_QUANTITY")) return "Selecciona una cantidad válida de sondas.";
  if (message.includes("MDAS_CAPACITY_CHANGED_RETRY")) return "La capacidad del MDAS cambió. Actualiza el almacenamiento e inténtalo de nuevo.";
  return "No se pudo completar la operación de la sonda.";
}

function rpcErrorMessage(data: unknown): string | null {
  if (data === null || typeof data !== "object" || Array.isArray(data)) return null;
  const error = (data as { error?: unknown }).error;
  return typeof error === "string" ? error : null;
}

export function ShipLoadoutPanel({
  canUnpack,
  canManageModules,
  isInFlight,
  currentProbeLocation,
  onShipUpdated,
  onModulesChange,
  onStorageDetailsChange,
  onRegisterRefillHandler,
  onRegisterRefillAvailability,
}: {
  canUnpack: boolean;
  canManageModules: boolean;
  isInFlight: boolean;
  currentProbeLocation: {
    system_x: number;
    system_y: number;
    system_z: number;
    planet_number: number;
    planet_name: string;
    coordinate: string;
  } | null;
  onShipUpdated: () => void;
  onModulesChange: (modules: ShipModule[]) => void;
  onStorageDetailsChange: (details: { cargo: { used_m3: number; capacity_m3: number }; liquid_tanks: LiquidTank[] }) => void;
  onRegisterRefillHandler: (handler: ((resource: ShipRefillResource) => Promise<string>) | null) => void;
  onRegisterRefillAvailability: (availability: ShipRefillAvailability) => void;
}) {
  const [loadout, setLoadout] = useState<Loadout | null>(null);
  const [loading, setLoading] = useState(true);
  const [busyGood, setBusyGood] = useState<string | null>(null);
  const [busyModule, setBusyModule] = useState<string | null>(null);
  const [busyModuleAction, setBusyModuleAction] = useState<"install" | "remove" | null>(null);
  const [quantities, setQuantities] = useState<Record<string, number>>({});
  const [probeCycleSelections, setProbeCycleSelections] = useState<Record<string, number>>({});
  const [tankSelections, setTankSelections] = useState<Record<string, string>>({});
  const [tankTransferQuantities, setTankTransferQuantities] = useState<Record<string, number>>({});
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [activeSection, setActiveSection] = useState<"modules" | "storage">("modules");
  const [expandedModuleId, setExpandedModuleId] = useState<string | null>(null);
  const [foodSelectorOpen, setFoodSelectorOpen] = useState(false);
  const loadRequestId = useRef(0);
  const mountedRef = useRef(true);

  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
      loadRequestId.current += 1;
    };
  }, []);

  const load = useCallback(async (showLoading = true) => {
    const requestId = ++loadRequestId.current;
    if (showLoading && mountedRef.current) setLoading(true);

    try {
      const { data, error: loadError } = await supabase.rpc("get_ship_loadout");
      if (!mountedRef.current || requestId !== loadRequestId.current) return;

      if (loadError) {
        setLoadout(null);
        onModulesChange([]);
        onStorageDetailsChange({ cargo: { used_m3: 0, capacity_m3: 0 }, liquid_tanks: [] });
        setError(backendErrorMessage(loadError, "No se pudo consultar la configuración de la nave."));
      } else if (data === null) {
        setLoadout(null);
        onModulesChange([]);
        onStorageDetailsChange({ cargo: { used_m3: 0, capacity_m3: 0 }, liquid_tanks: [] });
        setError("No se encontró una configuración de nave disponible.");
      } else {
        const nextLoadout = data as unknown as Loadout;
        setLoadout(nextLoadout);
        onModulesChange(nextLoadout.modules);
        onStorageDetailsChange({ cargo: nextLoadout.cargo, liquid_tanks: nextLoadout.liquid_tanks });
        setError(null);
      }
    } catch (loadException) {
      if (!mountedRef.current || requestId !== loadRequestId.current) return;
      setLoadout(null);
      onModulesChange([]);
      setError(backendErrorMessage(
        loadException,
        "No se pudo consultar la configuración de la nave. Comprueba la conexión e inténtalo de nuevo.",
      ));
    } finally {
      if (mountedRef.current && requestId === loadRequestId.current && showLoading) {
        setLoading(false);
      }
    }
  }, [onModulesChange, onStorageDetailsChange]);

  useEffect(() => {
    void load();
  }, [load]);

  useEffect(() => {
    const hasDeployedProbes = loadout?.mdas_modules.some((mdas) =>
      mdas.slots.some((slot) => slot.instance.status === "deployed"),
    ) ?? false;
    if (!hasDeployedProbes && !isInFlight) return;
    const refreshId = window.setInterval(() => {
      void load(false);
    }, 30_000);
    return () => window.clearInterval(refreshId);
  }, [loadout, load, isInFlight]);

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

  async function integrateProbe(
    probe: Pick<ProbeInventoryItem, "probe_code" | "probe_type">,
    quantity: number,
  ) {
    if (quantity <= 0 || busyGood !== null) return;
    setBusyGood(probe.probe_code);
    setError(null);
    setNotice(null);
    const { data, error: operationError } = await supabase.rpc("integrate_probe_to_mdas", {
      p_probe_code: probe.probe_code,
      p_quantity: quantity,
    });
    if (operationError) {
      setError(backendErrorMessage(operationError, probeErrorMessage(operationError.message)));
    } else {
      const resultError = rpcErrorMessage(data);
      if (resultError) {
        setError(probeErrorMessage(resultError));
      } else {
        setNotice(quantity + (quantity === 1 ? " sonda integrada en el MDAS." : " sondas integradas en el MDAS."));
        await load();
        onShipUpdated();
      }
    }
    setBusyGood(null);
  }

  async function integrateStoredProbe(probe: ProbeInstanceSummary) {
    if (probe.remaining_life_cycles <= 0 || busyGood !== null) return;
    setBusyGood("probe:" + probe.id);
    setError(null);
    setNotice(null);
    const { data, error: operationError } = await supabase.rpc("integrate_stored_probe_to_mdas", {
      p_probe_instance_id: probe.id,
    });
    if (operationError) {
      setError(backendErrorMessage(operationError, probeErrorMessage(operationError.message)));
    } else {
      const resultError = rpcErrorMessage(data);
      if (resultError) {
        setError(probeErrorMessage(resultError));
      } else {
        setNotice("Sonda integrada en el MDAS.");
        await load();
        onShipUpdated();
      }
    }
    setBusyGood(null);
  }

  async function runProbeOperation(
    probe: ProbeInstanceSummary,
    operation: "deploy" | "retrieve" | "unload",
    cycles?: number,
  ) {
    if (busyGood !== null) return;
    setBusyGood("probe:" + probe.id);
    setError(null);
    setNotice(null);

    try {
      const response = operation === "deploy"
        ? await supabase.rpc("deploy_probe", {
            p_probe_instance_id: probe.id,
            p_cycles: cycles ?? 1,
          })
        : operation === "retrieve"
          ? await supabase.rpc("retrieve_probe", { p_probe_instance_id: probe.id })
          : await supabase.rpc("unload_probe", { p_probe_instance_id: probe.id });
      const { data, error: operationError } = response;

      if (operationError) {
        setError(backendErrorMessage(operationError, probeErrorMessage(operationError.message)));
        return;
      }

      const resultError = rpcErrorMessage(data);
      if (resultError) {
        setError(probeErrorMessage(resultError));
        return;
      }

      setNotice(
        operation === "deploy"
          ? "Sonda desplegada."
          : operation === "retrieve"
            ? "Sonda recuperada."
            : "Recursos transferidos desde la sonda hasta los almacenamientos disponibles.",
      );
      await load();
      onShipUpdated();
    } catch (operationError) {
      const message = operationError instanceof Error
        ? operationError.message
        : String(operationError);
      setError(probeErrorMessage(message));
    } finally {
      setBusyGood(null);
    }
  }

  async function mountFood(item: CargoItem) {
    if (busyGood || !canUnpack) return;
    setBusyGood(item.good_code);
    setError(null);
    setNotice(null);
    const { data, error: operationError } = await supabase.rpc("mount_ship_food", {
      p_good_code: item.good_code,
    });
    if (operationError) {
      setError(backendErrorMessage(operationError, unpackErrorMessage(operationError.message)));
    } else {
      const result = data as unknown as FoodOperationResult;
      if (result.error) {
        setError(unpackErrorMessage(result.error));
      } else {
        const returned = result.previous_quantity_returned ?? 0;
        setNotice(
          item.name + " montado · " + format(result.quantity_loaded ?? 0) + " unidades cargadas"
          + (returned > 0 ? " · " + format(returned) + " unidades anteriores devueltas a bodega." : "."),
        );
        setFoodSelectorOpen(false);
        await load();
        onShipUpdated();
      }
    }
    setBusyGood(null);
  }

  async function reloadFood(item?: CargoItem) {
    if (busyGood || !canUnpack) return;
    setBusyGood(item?.good_code ?? "food");
    setError(null);
    setNotice(null);
    const { data, error: operationError } = await supabase.rpc("reload_ship_food");
    if (operationError) {
      setError(backendErrorMessage(operationError, unpackErrorMessage(operationError.message)));
    } else {
      const result = data as unknown as FoodOperationResult;
      if (result.error) {
        setError(unpackErrorMessage(result.error));
      } else {
        setNotice(
          (item?.name ?? loadout?.food_storage.mounted_good_name ?? "Alimento") + " recargado · +" + format(result.food_added ?? 0) + " UN"
          + " · " + format(result.quantity_loaded ?? 0) + " unidades.",
        );
        await load();
        onShipUpdated();
      }
    }
    setBusyGood(null);
  }

  async function unmountFood() {
    if (busyGood || !canUnpack) return;
    setBusyGood("food");
    setError(null);
    setNotice(null);
    const { data, error: operationError } = await supabase.rpc("unmount_ship_food");
    if (operationError) {
      setError(backendErrorMessage(operationError, unpackErrorMessage(operationError.message)));
    } else {
      const result = data as unknown as FoodOperationResult;
      if (result.error) {
        setError(unpackErrorMessage(result.error));
      } else {
        setNotice(
          "Alimento desmontado · " + format(result.quantity_returned ?? 0)
          + " unidades devueltas a la bodega.",
        );
        await load();
        onShipUpdated();
      }
    }
    setBusyGood(null);
  }


  async function storeLiquid(item: CargoItem, tank: LiquidTank, quantity: number) {
    if (quantity <= 0 || busyGood || !canUnpack) return;
    setBusyGood(item.good_code);
    setError(null);
    setNotice(null);
    const { data, error: operationError } = await supabase.rpc("store_ship_liquid_tank", {
      p_module_id: tank.id,
      p_good_code: item.good_code,
      p_quantity: quantity,
    });

    if (operationError) {
      setError(backendErrorMessage(operationError, unpackErrorMessage(operationError.message)));
    } else {
      const resultError = rpcErrorMessage(data);
      if (resultError) {
        setError(unpackErrorMessage(resultError));
      } else {
        setNotice(formatLitres(quantity) + " L de " + item.name + " almacenados.");
        await load();
        onShipUpdated();
      }
    }
    setBusyGood(null);
  }

  async function transferTank(tank: LiquidTank, quantity: number) {
    if (quantity <= 0 || busyGood || !canUnpack) return;
    const target = tank.functional_type === "fuel"
      ? "engine"
      : tank.functional_type === "water" ? "water" : null;
    if (!target || (target === "engine" && !canManageModules)) return;

    setBusyGood(tank.id);
    setError(null);
    setNotice(null);
    const rpcName = target === "engine"
      ? "transfer_liquid_tank_to_engine"
      : "transfer_liquid_tank_to_water";
    const { data, error: operationError } = await supabase.rpc(rpcName, {
      p_module_id: tank.id,
      p_quantity: quantity,
    });

    if (operationError) {
      setError(backendErrorMessage(operationError, unpackErrorMessage(operationError.message)));
    } else {
      const resultError = rpcErrorMessage(data);
      if (resultError) {
        setError(unpackErrorMessage(resultError));
      } else {
        const targetLabel = target === "engine" ? "motor" : "depósito de agua";
        setNotice(formatLitres(quantity) + " L transferidos del tanque al " + targetLabel + ".");
        await load();
        onShipUpdated();
      }
    }
    setBusyGood(null);
  }

  const refillResource = useCallback(async (resource: ShipRefillResource): Promise<string> => {
    if (!loadout) throw new Error("No se ha cargado la configuración de la nave.");
    if (busyGood) throw new Error("Hay otra operación de suministros en curso.");
    if (!canUnpack) throw new Error("La nave no está en una ubicación donde pueda transferir suministros.");
    if (resource === "fuel" && !canManageModules) {
      throw new Error("El combustible solo puede transferirse durante una parada de recarga en un planeta.");
    }

    setBusyGood("refill:" + resource);
    setError(null);
    setNotice(null);

    try {
      let transferred = 0;
      if (resource === "fuel") {
        const engine = loadout.modules.find((module) => module.family === "engine");
        if (!engine) throw new Error("No hay un motor instalado.");
        const acceptedFuelTypes = engine.accepted_fuel_types ?? [];
        let current = Number(loadout.fuel.current);
        const maximum = Number(loadout.fuel.maximum);
        let currentFuelType = loadout.fuel.fuel_type;

        for (const tank of loadout.liquid_tanks) {
          const remainingCapacity = maximum - current;
          if (remainingCapacity <= 0) break;
          if (tank.functional_type !== "fuel" || !tank.fuel_type || tank.quantity_l <= 0) continue;
          if (!acceptedFuelTypes.includes(tank.fuel_type)) continue;
          if (current > 0 && (!currentFuelType || currentFuelType !== tank.fuel_type)) continue;

          const quantity = Math.floor((Math.min(tank.quantity_l, remainingCapacity) + 1e-9) * 1000) / 1000;
          if (quantity <= 0) continue;

          const { data, error: operationError } = await supabase.rpc("transfer_liquid_tank_to_engine", {
            p_module_id: tank.id,
            p_quantity: quantity,
          });
          if (operationError) throw new Error(backendErrorMessage(operationError, unpackErrorMessage(operationError.message)));
          const resultError = rpcErrorMessage(data);
          if (resultError) throw new Error(unpackErrorMessage(resultError));

          const result = data as { fuel?: number; fuel_added_l?: number };
          current = Number(result.fuel ?? current + quantity);
          currentFuelType = tank.fuel_type;
          transferred += Number(result.fuel_added_l ?? quantity);
        }

        if (transferred <= 0) {
          await load(false);
          return "";
        }
      } else {
        if (!loadout.modules.some((module) => module.family === "water_tank")) {
          throw new Error("No hay un módulo de agua instalado.");
        }
        let current = Number(loadout.water.current);
        const maximum = Number(loadout.water.maximum);

        for (const tank of loadout.liquid_tanks) {
          const remainingCapacity = maximum - current;
          if (remainingCapacity <= 0) break;
          if (tank.functional_type !== "water" || tank.good_code !== "water" || tank.quantity_l <= 0) continue;

          // The only water good currently configured is 1.00 water units per litre.
          const quantity = Math.floor((Math.min(tank.quantity_l, remainingCapacity) + 1e-9) * 1000) / 1000;
          if (quantity <= 0) continue;

          const { data, error: operationError } = await supabase.rpc("transfer_liquid_tank_to_water", {
            p_module_id: tank.id,
            p_quantity: quantity,
          });
          if (operationError) throw new Error(backendErrorMessage(operationError, unpackErrorMessage(operationError.message)));
          const resultError = rpcErrorMessage(data);
          if (resultError) throw new Error(unpackErrorMessage(resultError));

          const result = data as { water?: number; water_added_l?: number };
          current = Number(result.water ?? current + quantity);
          transferred += Number(result.water_added_l ?? quantity);
        }

        if (transferred <= 0) {
          await load(false);
          return "";
        }
      }

      const message = resource === "fuel"
        ? formatLitres(transferred) + " L de combustible transferidos al motor."
        : formatLitres(transferred) + " L de agua transferidos al depósito de agua.";
      setNotice(message);
      await load(false);
      onShipUpdated();
      return message;
    } catch (refillError) {
      const message = refillError instanceof Error ? refillError.message : String(refillError);
      setError(message);
      throw refillError;
    } finally {
      setBusyGood(null);
    }
  }, [loadout, busyGood, canUnpack, canManageModules, load, onShipUpdated]);

  useEffect(() => {
    onRegisterRefillHandler(refillResource);
    return () => onRegisterRefillHandler(null);
  }, [onRegisterRefillHandler, refillResource]);

  useEffect(() => {
    const engine = loadout?.modules.find((module) => module.family === "engine");
    const acceptedFuelTypes = engine?.accepted_fuel_types ?? [];
    const currentFuel = Number(loadout?.fuel.current ?? 0);
    const maximumFuel = Number(loadout?.fuel.maximum ?? 0);
    const fuelRemainingCapacity = Math.floor((maximumFuel - currentFuel + 1e-9) * 1000) / 1000;
    const currentFuelType = loadout?.fuel.fuel_type ?? null;
    const hasCompatibleFuel = Boolean(engine)
      && Boolean(loadout?.liquid_tanks.some((tank) => tank.functional_type === "fuel"
        && Boolean(tank.fuel_type)
        && acceptedFuelTypes.includes(tank.fuel_type!)
        && Math.floor((Number(tank.quantity_l) + 1e-9) * 1000) / 1000 > 0
        && (currentFuel <= 0 || currentFuelType === tank.fuel_type)));
    const hasWaterModule = Boolean(loadout?.modules.some((module) => module.family === "water_tank"));
    const currentWater = Number(loadout?.water.current ?? 0);
    const maximumWater = Number(loadout?.water.maximum ?? 0);
    const waterRemainingCapacity = Math.floor((maximumWater - currentWater + 1e-9) * 1000) / 1000;
    const hasWater = Boolean(loadout?.liquid_tanks.some((tank) =>
      tank.functional_type === "water"
      && tank.good_code === "water"
      && Math.floor((Number(tank.quantity_l) + 1e-9) * 1000) / 1000 > 0,
    ));
    onRegisterRefillAvailability({
      fuel: Boolean(loadout && canManageModules && fuelRemainingCapacity > 0 && hasCompatibleFuel),
      water: Boolean(loadout && canUnpack && hasWaterModule && waterRemainingCapacity > 0 && hasWater),
    });
  }, [loadout, canManageModules, canUnpack, onRegisterRefillAvailability]);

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
      {error ? <p className="ship-loadout__error" role="alert">{error}</p> : null}
      {notice ? <p className="ship-loadout__notice" role="status">{notice}</p> : null}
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
            const canRemoveFamily = module.family === "cargo_bay"
              || module.family === "liquid_tank"
              || module.family === "mdas"
              || module.family === "research"
              || module.family === "fabrication"
              || familyCount > 1;
            const isLastCargoBay = module.family === "cargo_bay" && familyCount === 1;
            const integratedProbeVolume = module.family === "mdas"
              ? (loadout.mdas_modules.find((item) => item.id === module.id)?.slots ?? [])
                  .reduce((total, slot) => total + slot.cargo_volume_m3, 0)
              : 0;
            const usedAfterRemoval = isLastCargoBay
              ? loadout.cargo.used_m3
              : loadout.cargo.used_m3 + module.packaged_volume_m3 + integratedProbeVolume;
            const cargoCapacityAfterRemoval = Math.max(0, loadout.cargo.capacity_m3 - module.cargo_capacity_m3);
            const fuelCapacityAfterRemoval = Math.max(1, loadout.fuel.maximum - module.fuel_capacity);
            const foodCapacityAfterRemoval = Math.max(1, loadout.food.maximum - module.food_capacity);
            const waterCapacityAfterRemoval = Math.max(1, loadout.water.maximum - module.water_capacity);
            const liquidTank = module.family === "liquid_tank"
              ? loadout.liquid_tanks.find((tank) => tank.id === module.id)
              : null;
            const removalBlocker = !canManageModules
              ? "Disponible al acoplarse a un planeta."
              : (liquidTank?.quantity_l ?? 0) > 0
                ? "Vacía el tanque antes de retirarlo."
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
              <>
              <article className="ship-module" key={module.id}>
                <Icon size={16} strokeWidth={1.7} />
                <div className="ship-module__identity">
                  {module.family === "vending" ? (
                    <button type="button" className="ship-module__expand" aria-expanded={expandedModuleId === module.id}
                      onClick={() => setExpandedModuleId((current) => current === module.id ? null : module.id)}>
                      <strong>{module.name}</strong>
                      <span>{format(module.physical_volume_m3)} m³ instalados{capacity ? " · " + capacity : ""}</span>
                    </button>
                  ) : (
                    <>
                      <strong>{module.name}</strong>
                      <span>{format(module.physical_volume_m3)} m³ instalados{capacity ? " · " + capacity : ""}</span>
                    </>
                  )}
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
              {module.family === "vending" && expandedModuleId === module.id ? (
                <div className="ship-food-hologram">
                  <div className="ship-food-hologram__status">
                    <div>
                      <span className="ship-food-hologram__eyebrow">Alimento montado</span>
                      <strong>{loadout.food_storage.mounted_good_name ?? "Sin alimento montado"}</strong>
                      <small>{format(loadout.food.current)} / {format(loadout.food.maximum)} UN en depósito</small>
                    </div>
                    <div className="ship-food-hologram__meter"><span style={{ width: foodPercent + "%" }} /></div>
                  </div>
                  <div className="ship-food-hologram__actions">
                    <button type="button" className="ship-loadout__secondary ship-food-hologram__reload"
                      disabled={!loadout.food_storage.mounted_good_code || !canUnpack || busyGood !== null || loadout.food.current >= loadout.food.maximum}
                      onClick={() => void reloadFood()}>
                      <Warehouse size={14} aria-hidden="true" /> Recargar
                    </button>
                    <button type="button"
                      className={"ship-food-hologram__mount" + (loadout.food_storage.mounted_good_code ? " is-mounted" : " is-empty")}
                      aria-label={loadout.food_storage.mounted_good_code ? "Gestionar alimento montado" : "Montar alimento"}
                      title={loadout.food_storage.mounted_good_code ? "Gestionar alimento montado" : "Montar alimento"}
                      onClick={() => setFoodSelectorOpen(true)}>
                      {loadout.food_storage.mounted_good_code ? <Candy size={19} /> : <CandyOff size={19} />}
                    </button>
                  </div>
                  {loadout.food_storage.legacy_food_units > 0 ? (
                    <small className="ship-food-hologram__legacy">Reserva anterior · {format(loadout.food_storage.legacy_food_units)} UN</small>
                  ) : null}
                </div>
              ) : null}
              </>
            );
          })}
        </div>
      </section>
      ) : null}

      {foodSelectorOpen ? (
        <div className="ship-food-modal__backdrop" role="presentation" onMouseDown={(event) => { if (event.target === event.currentTarget) setFoodSelectorOpen(false); }}>
          <section className="ship-food-modal" role="dialog" aria-modal="true" aria-labelledby="ship-food-modal-title">
            <div className="ship-food-modal__heading">
              <h3 id="ship-food-modal-title">Seleccione alimento</h3>
              <button type="button" aria-label="Cerrar" onClick={() => setFoodSelectorOpen(false)}><span aria-hidden="true">×</span></button>
            </div>
            {loadout.food_storage.mounted_good_code ? (
              <div className="ship-food-modal__mounted">
                <span>Montado</span><strong>{loadout.food_storage.mounted_good_name}</strong>
                <small>{format(loadout.food_storage.mounted_item_quantity)} unidades · {format(loadout.food_storage.mounted_food_units)} UN</small>
                <button type="button" className="ship-loadout__secondary" disabled={!canUnpack || busyGood !== null}
                  onClick={() => void unmountFood()}>Desmontar</button>
              </div>
            ) : null}
            <div className="ship-food-modal__list">
              {loadout.cargo.items.filter((item) => item.category === "food" && item.food_units_per_item !== null && item.quantity > 0).map((item) => (
                <button type="button" className="ship-food-option" key={item.good_code}
                  disabled={!canUnpack || busyGood !== null}
                  onClick={() => void mountFood(item)}>
                  <span><strong>{item.name}</strong><small>{formatInventoryQuantity(item.quantity)} {quantityUnitLabel(item.quantity_unit)} disponibles</small></span>
                  <span className="ship-food-option__action">{busyGood === item.good_code ? "Montando…" : "Montar"}</span>
                </button>
              ))}
              {loadout.cargo.items.every((item) => item.category !== "food" || item.food_units_per_item === null || item.quantity <= 0) ? (
                <p className="ship-loadout__empty">No hay alimentos disponibles en la bodega.</p>
              ) : null}
            </div>
            {!canUnpack ? <p className="ship-food-modal__hint">Disponible al acoplarse a un planeta o durante un vuelo local activo.</p> : null}
          </section>
        </div>
      ) : null}

      {activeSection === "storage" ? (
        <>
          {loadout.mdas_modules.length > 0 ? (
            <section className="ship-loadout__section ship-loadout__mdas-section">
              <div className="ship-loadout__section-head">
                <div>
                  <p className="ship-loadout__eyebrow">Almacenamiento especializado</p>
                  <h3>MDAS · Sondas integradas</h3>
                </div>
                <strong>{loadout.mdas_modules.reduce((total, mdas) => total + mdas.slots.length, 0)} / {loadout.mdas_modules.reduce((total, mdas) => total + mdas.probe_capacity, 0)}</strong>
              </div>
              <div className="ship-loadout__mdas-list">
                {loadout.mdas_modules.map((mdas) => {
                  const occupiedSlots = new Map(mdas.slots.map((slot) => [slot.slot_number, slot]));
                  return (
                    <article className="ship-loadout__mdas" key={mdas.id}>
                      <div className="ship-loadout__mdas-heading">
                        <Radar size={16} strokeWidth={1.8} aria-hidden="true" />
                        <strong>{mdas.name}</strong>
                        <span>{mdas.slots.length} / {mdas.probe_capacity}</span>
                      </div>
                      <div className="ship-loadout__mdas-slots">
                        {Array.from({ length: mdas.probe_capacity }, (_, index) => {
                          const slotNumber = index + 1;
                          const probe = occupiedSlots.get(slotNumber);
                          return (
                            <div
                              className={"ship-loadout__mdas-slot" + (probe ? " is-occupied" : "")}
                              key={slotNumber}
                            >
                              <span>{slotNumber}</span>
                              <strong>{probe?.probe_name ?? "Libre"}</strong>
                              {probe ? (
                                <small>
                                  {probe.instance.status === "deployed"
                                    ? probe.instance.stop_reason ? "Lista" : "Operativa"
                                    : "Integrada"}
                                </small>
                              ) : null}
                            </div>
                          );
                        })}
                      </div>
                      {mdas.slots.length > 0 ? (
                        <div className="ship-loadout__probe-instance-list">
                          {mdas.slots.map((slot) => {
                            const probe = slot.instance;
                            const deployed = probe.status === "deployed";
                            const occupiedPercent = probe.capacity_m3 > 0
                              ? Math.min(100, probe.used_capacity_m3 / probe.capacity_m3 * 100)
                              : 0;
                            const busyKey = "probe:" + probe.id;
                            const stateLabel = deployed
                              ? probe.stop_reason === "capacity_full"
                                ? "Carga completa · lista"
                                : probe.stop_reason === "life_exhausted"
                                  ? "Vida agotada · lista"
                                  : probe.stop_reason === "planned_cycles_complete"
                                    ? "Lista para recoger"
                                    : "En operación"
                              : "Integrada";
                            const canRecoverHere = Boolean(
                              currentProbeLocation
                              && currentProbeLocation.system_x === probe.deployed_system_x
                              && currentProbeLocation.system_y === probe.deployed_system_y
                              && currentProbeLocation.system_z === probe.deployed_system_z
                              && currentProbeLocation.planet_number === probe.deployed_planet_number
                              && currentProbeLocation.coordinate === probe.deployed_coordinate
                            );
                            const maxDeploymentCycles = Math.min(5, probe.remaining_life_cycles);
                            const selectedCycles = Math.min(
                              maxDeploymentCycles,
                              Math.max(1, Math.floor(probeCycleSelections[probe.id] ?? maxDeploymentCycles)),
                            );
                            return (
                              <article className="ship-loadout__probe-instance" key={probe.id}>
                                <div className="ship-loadout__probe-instance-head">
                                  <strong>{probe.probe_name}</strong>
                                  <span>{stateLabel}</span>
                                </div>
                                <div className="ship-loadout__probe-metrics">
                                  <span>
                                    Vida · <strong>{probe.remaining_life_cycles}/{probe.life_capacity_cycles} ciclos</strong>
                                  </span>
                                  <span>
                                    Carga · <strong>{formatVolume(probe.used_capacity_m3)} / {formatVolume(probe.capacity_m3)} m³</strong>
                                  </span>
                                </div>
                                <div className="ship-loadout__probe-meter" aria-label={"Carga útil de " + probe.probe_name}>
                                  <span style={{ width: occupiedPercent + "%" }} />
                                </div>
                                {probe.deployed_ring_index !== null ? (
                                  <p className="ship-loadout__probe-location">
                                    Anillo {probe.deployed_ring_index} · ({probe.deployed_system_x}, {probe.deployed_system_y}, {probe.deployed_system_z})
                                    {" "}· {probe.deployed_planet_name ?? `Planeta ${probe.deployed_planet_number}`}
                                    {" "}· {probe.deployed_coordinate}
                                  </p>
                                ) : null}
                                {deployed && probe.deployment_cycles_planned !== null ? (
                                  <p className="ship-loadout__probe-location">
                                    Ciclos · {probe.deployment_cycles_completed}/{probe.deployment_cycles_planned}
                                  </p>
                                ) : null}
                                {probe.contents.length > 0 ? (
                                  <div className="ship-loadout__probe-contents">
                                    {probe.contents.map((item) => (
                                      <div key={item.good_code}>
                                        <span>{item.name}</span>
                                        <strong>{formatInventoryQuantity(item.quantity)} {quantityUnitLabel(item.quantity_unit)}</strong>
                                      </div>
                                    ))}
                                  </div>
                                ) : null}
                                <div className="ship-loadout__probe-actions">
                                  {deployed ? (
                                    canRecoverHere ? (
                                      <button
                                        type="button"
                                        className="ship-loadout__secondary"
                                        disabled={busyGood !== null}
                                        onClick={() => void runProbeOperation(probe, "retrieve")}
                                      >
                                        {busyGood === busyKey ? "Recuperando…" : "Recoger"}
                                      </button>
                                    ) : (
                                      <span className="ship-loadout__muted">
                                        Regresa a {probe.deployed_planet_name ?? "la ubicación de despliegue"} · {probe.deployed_coordinate} para recogerla.
                                      </span>
                                    )
                                  ) : (
                                    <>
                                      {probe.contents.length > 0 ? (
                                        <button
                                          type="button"
                                          className="ship-loadout__secondary"
                                          disabled={busyGood !== null}
                                          onClick={() => void runProbeOperation(probe, "unload")}
                                        >
                                          {busyGood === busyKey ? "Descargando…" : "Descargar recursos"}
                                        </button>
                                      ) : null}
                                      {probe.remaining_life_cycles > 0 && probe.contents.length === 0 && currentProbeLocation ? (
                                        <div className="ship-loadout__probe-deploy-controls">
                                          <label>
                                            <span>Ciclos</span>
                                            <select
                                              value={selectedCycles}
                                              disabled={busyGood !== null}
                                              onChange={(event) => setProbeCycleSelections((current) => ({
                                                ...current,
                                                [probe.id]: Number(event.target.value),
                                              }))}
                                            >
                                              {Array.from({ length: maxDeploymentCycles }, (_, index) => index + 1).map((cycles) => (
                                                <option key={cycles} value={cycles}>{cycles}</option>
                                              ))}
                                            </select>
                                          </label>
                                          <button
                                            type="button"
                                            className="ship-loadout__secondary"
                                            disabled={busyGood !== null}
                                            onClick={() => void runProbeOperation(probe, "deploy", selectedCycles)}
                                          >
                                            {busyGood === busyKey ? "Desplegando…" : "Lanzar sonda"}
                                          </button>
                                        </div>
                                      ) : null}
                                      {probe.remaining_life_cycles > 0 && probe.contents.length === 0 && !currentProbeLocation ? (
                                        <span className="ship-loadout__muted">
                                          Disponible desde una coordenada interplanetaria.
                                        </span>
                                      ) : null}
                                    </>
                                  )}
                                  {probe.remaining_life_cycles <= 0 ? (
                                    <span className="ship-loadout__muted">Vida útil agotada.</span>
                                  ) : null}
                                </div>
                              </article>
                            );
                          })}
                        </div>
                      ) : null}
                    </article>
                  );
                })}
              </div>
            </section>
          ) : null}
          {loadout.probe_inventory.length > 0 ? (
            <section className="ship-loadout__section ship-loadout__probe-section">
              <div className="ship-loadout__section-head">
                <div>
                  <p className="ship-loadout__eyebrow">Inventario especializado</p>
                  <h3>Sondas almacenadas</h3>
                </div>
                <strong>{loadout.probe_inventory.reduce((total, probe) => total + probe.quantity, 0)} U</strong>
              </div>
              <div className="ship-loadout__items">
                {loadout.probe_inventory.map((probe) => {
                  const compatibleMdases = loadout.mdas_modules.filter((mdas) => mdas.supported_probe_types.includes(probe.probe_type));
                  const freeSlots = compatibleMdases.reduce((total, mdas) => total + Math.max(0, mdas.probe_capacity - mdas.slots.length), 0);
                  const maximumToIntegrate = Math.min(probe.quantity, freeSlots);
                  const quantityKey = "probe:" + probe.probe_code;
                  const selectedQuantity = maximumToIntegrate > 0
                    ? Math.min(maximumToIntegrate, Math.max(1, Math.floor(quantities[quantityKey] ?? 1)))
                    : 0;
                  return (
                    <article className="ship-cargo-item ship-cargo-item--probe" key={probe.probe_code}>
                      <div className="ship-cargo-item__main">
                        <div>
                          <strong>{probe.name}</strong>
                          <span>{formatInventoryQuantity(probe.quantity)} U · {formatVolume(probe.total_volume_m3)} m³ en bodega</span>
                        </div>
                        <span className="ship-cargo-item__tag">Sonda · {probeTypeLabel(probe.probe_type)}</span>
                      </div>
                      {maximumToIntegrate > 0 ? (
                        <div className="ship-cargo-item__transfer">
                          <div className="ship-cargo-item__controls">
                            <label>
                              <span>U</span>
                              <input
                                type="number"
                                min={1}
                                max={maximumToIntegrate}
                                step={1}
                                value={selectedQuantity}
                                disabled={busyGood !== null}
                                onChange={(event) => setQuantities((current) => ({
                                  ...current,
                                  [quantityKey]: Math.min(maximumToIntegrate, Math.max(1, Math.floor(Number(event.target.value) || 1))),
                                }))}
                              />
                            </label>
                            <button
                              type="button"
                              disabled={busyGood !== null || selectedQuantity <= 0}
                              onClick={() => void integrateProbe(probe, selectedQuantity)}
                            >
                              {busyGood === probe.probe_code ? "Integrando…" : "Integrar al MDAS"}
                            </button>
                          </div>
                        </div>
                      ) : null}
                    </article>
                  );
                })}
              </div>
            </section>
          ) : null}
          {loadout.stored_probe_instances.length > 0 ? (
            <section className="ship-loadout__section ship-loadout__probe-section">
              <div className="ship-loadout__section-head">
                <div>
                  <p className="ship-loadout__eyebrow">Bodega · Unidades individuales</p>
                  <h3>Sondas fuera del MDAS</h3>
                </div>
                <strong>{loadout.stored_probe_instances.length} U</strong>
              </div>
              <div className="ship-loadout__items">
                {loadout.stored_probe_instances.map((probe) => {
                  const compatibleMdases = loadout.mdas_modules.filter((mdas) => mdas.supported_probe_types.includes(probe.probe_type));
                  const freeSlots = compatibleMdases.reduce(
                    (total, mdas) => total + Math.max(0, mdas.probe_capacity - mdas.slots.length),
                    0,
                  );
                  const canIntegrate = freeSlots > 0 && probe.remaining_life_cycles > 0;
                  const occupiedPercent = probe.capacity_m3 > 0
                    ? Math.min(100, probe.used_capacity_m3 / probe.capacity_m3 * 100)
                    : 0;
                  const busyKey = "probe:" + probe.id;
                  return (
                    <article className="ship-cargo-item ship-cargo-item--probe ship-cargo-item--stored" key={probe.id}>
                      <div className="ship-cargo-item__main">
                        <div>
                          <strong>{probe.probe_name}</strong>
                          <span>
                            {probe.remaining_life_cycles}/{probe.life_capacity_cycles} ciclos ·
                            {" "}{formatVolume(probe.used_capacity_m3)}/{formatVolume(probe.capacity_m3)} m³ útiles · {formatVolume(probe.cargo_volume_m3)} m³ de bodega
                          </span>
                        </div>
                        <span className="ship-cargo-item__tag">Sonda · {probeTypeLabel(probe.probe_type)}</span>
                      </div>
                      <div className="ship-loadout__probe-meter" aria-label={"Carga útil de " + probe.probe_name}>
                        <span style={{ width: occupiedPercent + "%" }} />
                      </div>
                      {probe.contents.length > 0 ? (
                        <div className="ship-loadout__probe-contents">
                          {probe.contents.map((item) => (
                            <div key={item.good_code}>
                              <span>{item.name}</span>
                              <strong>{formatInventoryQuantity(item.quantity)} {quantityUnitLabel(item.quantity_unit)}</strong>
                            </div>
                          ))}
                        </div>
                      ) : null}
                      <div className="ship-loadout__probe-actions">
                        {probe.contents.length > 0 ? (
                          <button
                            type="button"
                            className="ship-loadout__secondary"
                            disabled={busyGood !== null}
                            onClick={() => void runProbeOperation(probe, "unload")}
                          >
                            {busyGood === busyKey ? "Descargando…" : "Descargar recursos"}
                          </button>
                        ) : null}
                        {canIntegrate ? (
                          <button
                            type="button"
                            className="ship-loadout__secondary"
                            disabled={busyGood !== null}
                            onClick={() => void integrateStoredProbe(probe)}
                          >
                            {busyGood === busyKey ? "Integrando…" : "Integrar al MDAS"}
                          </button>
                        ) : null}
                        {probe.remaining_life_cycles <= 0 ? (
                          <span className="ship-loadout__muted">Vida útil agotada.</span>
                        ) : null}
                      </div>
                    </article>
                  );
                })}
              </div>
            </section>
          ) : null}
          {loadout.liquid_tanks.length > 0 ? (
            <section className="ship-loadout__section">
              <div className="ship-loadout__section-head">
                <div>
                  <p className="ship-loadout__eyebrow">Módulos de reserva</p>
                  <h3>Tanques de líquidos</h3>
                </div>
                <strong>{loadout.liquid_tanks.length}</strong>
              </div>
              <div className="ship-loadout__items">
                {loadout.liquid_tanks.map((tank) => {
                  const isFuelTank = tank.functional_type === "fuel" && tank.fuel_type !== null;
                  const isWaterTank = tank.functional_type === "water";
                  const transferMaximum = isFuelTank
                    ? canManageModules
                      ? Math.min(tank.quantity_l, Math.max(0, loadout.fuel.maximum - loadout.fuel.current))
                      : 0
                    : isWaterTank
                      ? Math.min(tank.quantity_l, Math.max(0, loadout.water.maximum - loadout.water.current))
                      : 0;
                  const selectedTransfer = transferMaximum > 0
                    ? Math.min(transferMaximum, Math.max(0.001, tankTransferQuantities[tank.id] ?? Math.min(1, transferMaximum)))
                    : 0;
                  const percent = tank.capacity_l > 0
                    ? Math.min(100, tank.quantity_l / tank.capacity_l * 100)
                    : 0;
                  return (
                    <article className="ship-cargo-item" key={tank.id}>
                      <div className="ship-cargo-item__main">
                        <div>
                          <strong>{tank.name}</strong>
                          <span>{tank.good_name ?? "Vacío"} · {formatLitres(tank.quantity_l)} / {formatLitres(tank.capacity_l)} L</span>
                        </div>
                        <span className="ship-cargo-item__tag ship-cargo-item__tag--water">Reserva</span>
                      </div>
                      <div className="ship-loadout__cargo-meter" aria-label={"Ocupación de " + tank.name}>
                        <span style={{ width: percent + "%" }} />
                      </div>
                      {isFuelTank || isWaterTank ? (
                        transferMaximum > 0 ? (
                          <div className="ship-cargo-item__transfer">
                            <div className="ship-cargo-item__controls">
                              <label>
                                <span>Litros</span>
                                <input
                                  type="number"
                                  min={0.001}
                                  max={transferMaximum}
                                  step={0.001}
                                  value={selectedTransfer}
                                  disabled={!canUnpack || busyGood !== null}
                                  onChange={(event) => setTankTransferQuantities((current) => ({
                                    ...current,
                                    [tank.id]: Math.max(0, Number(event.target.value) || 0),
                                  }))}
                                />
                              </label>
                              <button
                                type="button"
                                disabled={!canUnpack || busyGood !== null || selectedTransfer <= 0}
                                onClick={() => void transferTank(tank, selectedTransfer)}
                              >
                                {busyGood === tank.id
                                  ? "Transfiriendo…"
                                  : isFuelTank ? "Pasar al motor" : "Pasar al depósito"}
                              </button>
                            </div>
                          </div>
                        ) : (
                          <span className="ship-loadout__muted">
                            {tank.quantity_l <= 0
                              ? "Sin líquido almacenado."
                              : isFuelTank && !canManageModules
                                ? "El motor se repostará automáticamente al alcanzar el 10 % de reserva."
                                : isFuelTank ? "Motor lleno." : "Depósito de agua lleno."}
                          </span>
                        )
                      ) : tank.quantity_l > 0 ? (
                        <span className="ship-loadout__muted">No hay un módulo consumidor compatible.</span>
                      ) : null}
                    </article>
                  );
                })}
              </div>
            </section>
          ) : null}
          <section className="ship-loadout__section ship-loadout__food-section">
        <div className="ship-loadout__section-head">
          <div>
            <p className="ship-loadout__eyebrow">Expendedora</p>
            <h3>Alimento montado</h3>
          </div>
          <strong>{format(loadout.food.current)} / {format(loadout.food.maximum)} UN</strong>
        </div>
        <div className="ship-loadout__food-meter" aria-label="Alimentos almacenados">
          <span style={{ width: foodPercent + "%" }} />
        </div>
        {loadout.food_storage.mounted_good_code ? (
          <p className="ship-loadout__free-space">
            {loadout.food_storage.mounted_good_name ?? loadout.food_storage.mounted_good_code}
            {" · "}{format(loadout.food_storage.mounted_item_quantity)} unidades montadas
            {" · "}{format(loadout.food_storage.mounted_food_units)} UN
          </p>
        ) : (
          <p className="ship-loadout__muted">No hay un producto alimentario montado.</p>
        )}
        {loadout.food_storage.legacy_food_units > 0 ? (
          <p className="ship-loadout__muted">
            Reserva anterior sin identificar: {format(loadout.food_storage.legacy_food_units)} UN.
          </p>
        ) : null}
        <p className="ship-loadout__free-space">
          {format(Math.max(0, loadout.food.maximum - loadout.food.current))} UN libres
        </p>
        {loadout.food_storage.mounted_good_code ? (
          <div className="ship-cargo-item__controls">
            <button
              type="button"
              disabled={!canUnpack || busyGood !== null}
              onClick={() => void unmountFood()}
            >
              {busyGood === "food" ? "Desmontando…" : "Desmontar alimento"}
            </button>
          </div>
        ) : null}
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
        {loadout.cargo.items.length === 0 && loadout.packaged_modules.length === 0 && loadout.probe_inventory.length === 0 && loadout.stored_probe_instances.length === 0 ? (
          <p className="ship-loadout__empty">La bodega está vacía.</p>
        ) : (
          <div className="ship-loadout__items">
            {loadout.cargo.items.map((item) => {
              const isFuel = item.functional_type === "fuel" && item.fuel_type !== null;
              const isFood = item.category === "food" && item.food_units_per_item !== null;
              const isFoodIngredient = item.category === "food" && item.food_units_per_item === null;
              const isWater = item.functional_type === "water" && item.water_units_per_item !== null;
              const compatible = isFuel && engineFuelTypes.includes(item.fuel_type as string);
              return (
                <article className="ship-cargo-item" key={item.good_code}>
                  <div className="ship-cargo-item__main">
                    <div>
                      <strong>{item.name}</strong>
                      <span>{formatInventoryQuantity(item.quantity)} {quantityUnitLabel(item.quantity_unit)} · {formatVolume(item.total_volume_m3)} m³ de carga</span>
                    </div>
                    {isFuel ? <span className="ship-cargo-item__tag">Combustible</span> : null}
                    {isFood ? <span className="ship-cargo-item__tag ship-cargo-item__tag--food">Alimento</span> : null}
                    {isFoodIngredient ? <span className="ship-cargo-item__tag ship-cargo-item__tag--food">Ingrediente</span> : null}
                    {isWater ? <span className="ship-cargo-item__tag ship-cargo-item__tag--water">Agua</span> : null}
                  </div>
                  {isFuel ? (() => {
                    const compatibleTanks = loadout.liquid_tanks.filter((tank) => (
                      tank.good_code === null || tank.good_code === item.good_code
                    ));
                    const selectedTank = compatibleTanks.find((tank) => tank.id === tankSelections[item.good_code])
                      ?? compatibleTanks[0]
                      ?? null;
                    const maximumToStore = Math.min(item.quantity, selectedTank?.free_l ?? 0);
                    const selectedQuantity = maximumToStore > 0
                      ? Math.min(maximumToStore, Math.max(0.001, quantities[item.good_code] ?? Math.min(1, maximumToStore)))
                      : 0;
                    return (
                      <div className="ship-cargo-item__transfer">
                        <div className="ship-cargo-item__fuel-value">
                          <Fuel size={14} />
                          <span>Combustible · {formatInventoryQuantity(item.quantity)} {quantityUnitLabel(item.quantity_unit)}</span>
                        </div>
                        {!compatible ? (
                          <span className="ship-loadout__muted">No compatible con el motor instalado.</span>
                        ) : loadout.liquid_tanks.length === 0 ? (
                          <span className="ship-loadout__muted">Instala un tanque de reserva para cargar Petreoro.</span>
                        ) : compatibleTanks.length === 0 ? (
                          <span className="ship-loadout__muted">No hay un tanque vacío o compatible.</span>
                        ) : maximumToStore <= 0 ? (
                          <span className="ship-loadout__muted">Los tanques compatibles están llenos.</span>
                        ) : (
                          <div className="ship-cargo-item__controls">
                            {compatibleTanks.length > 1 ? (
                              <label>
                                <span>Tanque</span>
                                <select
                                  value={selectedTank?.id ?? ""}
                                  disabled={!canUnpack || busyGood !== null}
                                  onChange={(event) => setTankSelections((current) => ({
                                    ...current,
                                    [item.good_code]: event.target.value,
                                  }))}
                                >
                                  {compatibleTanks.map((tank) => (
                                    <option key={tank.id} value={tank.id}>
                                      {tank.name} · {formatLitres(tank.free_l)} L libres
                                    </option>
                                  ))}
                                </select>
                              </label>
                            ) : null}
                            <label>
                              <span>Litros</span>
                              <input
                                type="number"
                                min={0.001}
                                max={maximumToStore}
                                step={0.001}
                                value={selectedQuantity}
                                disabled={!canUnpack || busyGood !== null}
                                onChange={(event) => setQuantities((current) => ({
                                  ...current,
                                  [item.good_code]: Math.max(0, Number(event.target.value) || 0),
                                }))}
                              />
                            </label>
                            <button
                              type="button"
                              disabled={!canUnpack || busyGood !== null || !selectedTank || selectedQuantity <= 0}
                              onClick={() => selectedTank && void storeLiquid(item, selectedTank, selectedQuantity)}
                            >
                              {busyGood === item.good_code ? "Almacenando…" : "Almacenar"}
                            </button>
                          </div>
                        )}
                        {!canUnpack ? <span className="ship-loadout__muted">Disponible al acoplarse a un planeta o durante un vuelo local activo.</span> : null}
                      </div>
                    );
                  })() : null}
                  {isFood ? (() => {
                    const isMounted = loadout.food_storage.mounted_good_code === item.good_code;
                    const availableCapacity = Math.max(
                      0,
                      loadout.food.maximum - (isMounted
                        ? loadout.food.current
                        : loadout.food_storage.legacy_food_units),
                    );
                    const canLoad = availableCapacity > 0;
                    return (
                      <div className="ship-cargo-item__transfer">
                        <div className="ship-cargo-item__food-value">
                          <Utensils size={14} />
                          <span>{format(item.food_units_per_item as number)} UN por unidad</span>
                        </div>
                        {!canLoad ? (
                          <span className="ship-loadout__muted">La reserva anterior ocupa toda la capacidad de la expendedora.</span>
                        ) : (
                          <div className="ship-cargo-item__controls">
                            <button
                              type="button"
                              disabled={!canUnpack || busyGood !== null}
                              onClick={() => isMounted ? void reloadFood(item) : void mountFood(item)}
                            >
                              {busyGood === item.good_code
                                ? (isMounted ? "Recargando…" : "Montando…")
                                : isMounted ? "Recargar" : "Montar"}
                            </button>
                          </div>
                        )}
                        {!canUnpack ? (
                          <span className="ship-loadout__muted">Disponible al acoplarse a un planeta o durante un vuelo local activo.</span>
                        ) : null}
                      </div>
                    );
                  })() : null}
                  {isFoodIngredient ? <p className="ship-loadout__muted">Ingrediente para elaboración en taller.</p> : null}

                  {isWater ? (() => {
                    const compatibleTanks = loadout.liquid_tanks.filter((tank) => (
                      tank.good_code === null || tank.good_code === item.good_code
                    ));
                    const selectedTank = compatibleTanks.find((tank) => tank.id === tankSelections[item.good_code])
                      ?? compatibleTanks[0]
                      ?? null;
                    const maximumToStore = Math.min(item.quantity, selectedTank?.free_l ?? 0);
                    const selectedQuantity = maximumToStore > 0
                      ? Math.min(maximumToStore, Math.max(0.001, quantities[item.good_code] ?? Math.min(1, maximumToStore)))
                      : 0;
                    return (
                      <div className="ship-cargo-item__transfer">
                        <div className="ship-cargo-item__water-value">
                          <Droplets size={14} />
                          <span>Agua · {format(item.quantity)} L</span>
                        </div>
                        {loadout.liquid_tanks.length === 0 ? (
                          <span className="ship-loadout__muted">Instala un tanque de reserva para almacenar agua.</span>
                        ) : compatibleTanks.length === 0 ? (
                          <span className="ship-loadout__muted">No hay un tanque vacío o compatible.</span>
                        ) : maximumToStore <= 0 ? (
                          <span className="ship-loadout__muted">Los tanques compatibles están llenos.</span>
                        ) : (
                          <div className="ship-cargo-item__controls">
                            {compatibleTanks.length > 1 ? (
                              <label>
                                <span>Tanque</span>
                                <select
                                  value={selectedTank?.id ?? ""}
                                  disabled={!canUnpack || busyGood !== null}
                                  onChange={(event) => setTankSelections((current) => ({
                                    ...current,
                                    [item.good_code]: event.target.value,
                                  }))}
                                >
                                  {compatibleTanks.map((tank) => (
                                    <option key={tank.id} value={tank.id}>
                                      {tank.name} · {format(tank.free_l)} L libres
                                    </option>
                                  ))}
                                </select>
                              </label>
                            ) : null}
                            <label>
                              <span>Litros</span>
                              <input
                                type="number"
                                min={0.001}
                                max={maximumToStore}
                                step={0.001}
                                value={selectedQuantity}
                                disabled={!canUnpack || busyGood !== null}
                                onChange={(event) => setQuantities((current) => ({
                                  ...current,
                                  [item.good_code]: Math.max(0, Number(event.target.value) || 0),
                                }))}
                              />
                            </label>
                            <button
                              type="button"
                              disabled={!canUnpack || busyGood !== null || !selectedTank || selectedQuantity <= 0}
                              onClick={() => selectedTank && void storeLiquid(item, selectedTank, selectedQuantity)}
                            >
                              {busyGood === item.good_code ? "Almacenando…" : "Almacenar"}
                            </button>
                          </div>
                        )}
                        {!canUnpack ? <span className="ship-loadout__muted">Disponible al acoplarse a un planeta o durante un vuelo local activo.</span> : null}
                      </div>
                    );
                  })() : null}
                </article>
              );
            })}
          </div>
        )}
      </section>
        </>
      ) : null}

    </div>
  );
}
