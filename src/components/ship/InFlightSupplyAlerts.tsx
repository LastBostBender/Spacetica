import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { Droplets, Fuel, LoaderCircle, Utensils, X } from "lucide-react";
import { supabase } from "../../lib/supabase";
import { backendErrorMessage } from "../../lib/backendErrors";
import { formatDisplayNumber } from "../../lib/numberFormat";
import { isSupplyNotificationEnabled, type SupplyNotificationPreferences, type SupplyResource } from "../../lib/notificationPreferences";

export type { SupplyResource } from "../../lib/notificationPreferences";

type ShipSupply = {
  id: string;
  fuel: number;
  max_fuel: number;
  fuel_type: string | null;
  food: number;
  max_food: number;
  water: number;
  max_water: number;
};

type CargoItem = {
  good_code: string;
  name: string;
  functional_type: string;
  quantity_unit: string;
  fuel_type: string | null;
  fuel_units_per_unit: number | null;
  category: string;
  food_units_per_item: number | null;
  water_units_per_item: number | null;
  quantity: number;
};

type LiquidFuelTank = {
  id: string;
  good_code: string | null;
  good_name: string | null;
  functional_type: string | null;
  fuel_type: string | null;
  quantity_unit: string | null;
  fuel_units_per_unit: number | null;
  quantity_l: number;
};

type Loadout = {
  modules: Array<{ family: string; accepted_fuel_types: string[] }>;
  liquid_tanks: LiquidFuelTank[];
  cargo: { items: CargoItem[] };
};

type Candidate = {
  item: Pick<CargoItem, "good_code" | "name" | "quantity_unit">;
  packages: number;
  addedUnits: number;
  tankId?: string;
};

const resourceLabels: Record<SupplyResource, string> = {
  fuel: "combustible",
  food: "alimentos",
  water: "agua",
};

const resourceIcons = {
  fuel: Fuel,
  food: Utensils,
  water: Droplets,
};

function transferCandidate(
  resource: SupplyResource,
  loadout: Loadout,
  ship: ShipSupply,
): Candidate | null {
  const current = Number(ship[resource]);
  const maximum = Number(ship[resource === "fuel" ? "max_fuel" : resource === "food" ? "max_food" : "max_water"]);
  const free = Math.max(0, maximum - current);
  if (free <= 0) return null;

  if (resource === "fuel") {
    const acceptedFuelTypes = loadout.modules
      .filter((module) => module.family === "engine")
      .flatMap((module) => module.accepted_fuel_types ?? []);
    const candidates = loadout.liquid_tanks.flatMap((tank) => {
      const conversion = Number(tank.fuel_units_per_unit);
      if (
        tank.functional_type !== "fuel"
        || !tank.fuel_type
        || tank.fuel_type !== ship.fuel_type
        || !acceptedFuelTypes.includes(tank.fuel_type)
        || !Number.isFinite(conversion)
        || conversion <= 0
        || tank.quantity_l <= 0
      ) return [];

      const quantity = Math.floor(
        Math.min(tank.quantity_l, free / conversion) * 1000 + 0.000001,
      ) / 1000;
      if (quantity <= 0) return [];
      return [{
        item: {
          good_code: tank.good_code ?? "",
          name: tank.good_name ?? "Combustible en reserva",
          quantity_unit: tank.quantity_unit ?? "L",
        },
        packages: quantity,
        addedUnits: quantity * conversion,
        tankId: tank.id,
      }];
    });
    candidates.sort((left, right) => right.addedUnits - left.addedUnits);
    return candidates[0] ?? null;
  }

  const candidates = loadout.cargo.items.flatMap((item) => {
    const unitsPerItem = resource === "food"
      ? Number(item.food_units_per_item)
      : Number(item.water_units_per_item);
    const compatible = resource === "food"
      ? item.category === "food" && item.food_units_per_item !== null
      : item.functional_type === "water" && item.water_units_per_item !== null;
    if (!compatible || !Number.isFinite(unitsPerItem) || unitsPerItem <= 0) return [];

    const quantity = Math.min(
      Math.max(0, Math.floor(Number(item.quantity) || 0)),
      Math.floor((free + 0.000001) / unitsPerItem),
    );
    if (quantity <= 0) return [];
    return [{ item, packages: quantity, addedUnits: quantity * unitsPerItem }];
  });

  candidates.sort((left, right) => right.addedUnits - left.addedUnits);
  return candidates[0] ?? null;
}

function quantityUnitLabel(unit: string): string {
  if (unit === "kg") return "kg";
  if (unit === "L") return "L";
  if (unit === "package") return "paq.";
  return "U";
}

function refillErrorMessage(error: unknown): string {
  const message = error && typeof error === "object" && "message" in error
    ? String((error as { message?: unknown }).message ?? "")
    : typeof error === "string" ? error : "";

  if (message.includes("SHIP_NOT_IN_ACTIVE_LOCAL_FLIGHT")) {
    return "El vuelo terminó antes de la transferencia. Comprueba la ubicación y vuelve a intentarlo.";
  }
  if (message.includes("SHIP_NOT_DOCKED_AT_PLANET")) {
    return "La nave debe estar acoplada a un planeta o en un vuelo local activo.";
  }
  if (message.includes("SHIP_ON_INTERSTELLAR_CARRIER")) {
    return "No se pueden transferir suministros durante un salto intersistémico.";
  }
  if (message.includes("INSUFFICIENT_GOOD_INVENTORY")) {
    return "La bodega ya no contiene esa cantidad de suministros.";
  }
  if (message.includes("INSUFFICIENT_ENGINE_FUEL_CAPACITY")
    || message.includes("INSUFFICIENT_VENDING_FOOD_CAPACITY")
    || message.includes("INSUFFICIENT_WATER_TANK_CAPACITY")) {
    return "El espacio libre del depósito ha cambiado. Actualiza la nave e inténtalo de nuevo.";
  }
  return backendErrorMessage(error, "No se pudo transferir el suministro.");
}

export function InFlightSupplyAlerts({
  ship,
  displayedShip,
  activeTripId,
  refueling,
  carrierStatus,
  expandSignal,
  now,
  notificationPreferences,
  onNotificationChange,
  onShipUpdated,
}: {
  ship: ShipSupply;
  displayedShip: ShipSupply;
  activeTripId: string | null;
  refueling: boolean;
  carrierStatus: string | null;
  expandSignal: number;
  now: number;
  notificationPreferences: SupplyNotificationPreferences;
  onNotificationChange: (collapsedResources: SupplyResource[]) => void;
  onShipUpdated: () => void;
}) {
  const [loadout, setLoadout] = useState<Loadout | null>(null);
  const [loadoutRevision, setLoadoutRevision] = useState(0);
  const [busyResource, setBusyResource] = useState<SupplyResource | null>(null);
  const [dismissedAlerts, setDismissedAlerts] = useState<string[]>([]);
  const [errors, setErrors] = useState<Partial<Record<SupplyResource, string>>>({});
  const [expandedUntil, setExpandedUntil] = useState<Record<string, number>>({});
  const serverNowRef = useRef(now);
  serverNowRef.current = now;
  const expandedAlertKeys = useMemo(
    () => Object.entries(expandedUntil)
      .filter(([, expiresAt]) => expiresAt > now)
      .map(([key]) => key),
    [expandedUntil, now],
  );
  const previousAlertKeys = useRef<string[]>([]);
  const currentAlertKeys = useRef<string[]>([]);

  const isLocalFlight = Boolean(activeTripId)
    && carrierStatus !== "boarded"
    && carrierStatus !== "in_transit";

  useEffect(() => {
    let active = true;

    if (!isLocalFlight) {
      setLoadout(null);
      setErrors({});
      return () => { active = false; };
    }

    setLoadout(null);
    void (async () => {
      try {
        const { data, error } = await supabase.rpc("get_ship_loadout");
        if (!active) return;
        if (error || !data) {
          setLoadout(null);
          return;
        }
        setLoadout(data as unknown as Loadout);
      } catch {
        if (active) setLoadout(null);
      }
    })();

    return () => { active = false; };
  }, [
    ship.id,
    activeTripId,
    isLocalFlight,
    loadoutRevision,
  ]);

  const candidates = useMemo(() => {
    if (!loadout || !isLocalFlight) return {} as Partial<Record<SupplyResource, Candidate>>;
    return {
      fuel: transferCandidate("fuel", loadout, displayedShip),
      food: transferCandidate("food", loadout, displayedShip),
      water: transferCandidate("water", loadout, displayedShip),
    };
  }, [loadout, isLocalFlight, displayedShip]);

  const alerts = (["fuel", "food", "water"] as const).flatMap((resource) => {
    const current = Number(displayedShip[resource]);
    const maximum = Number(displayedShip[
      resource === "fuel" ? "max_fuel" : resource === "food" ? "max_food" : "max_water"
    ]);
    const candidate = candidates[resource] ?? null;
    const alertKey = String(activeTripId) + ":" + resource;

    if (
      !isLocalFlight
      || maximum <= 0
      || !isSupplyNotificationEnabled(notificationPreferences, resource)
      || current > maximum * (notificationPreferences.resources[resource].threshold / 100)
      || dismissedAlerts.includes(alertKey)
    ) return [];

    return [{ resource, current, maximum, candidate, alertKey }];
  });

  const alertKeySignature = alerts.map((alert) => alert.alertKey).join("|");
  currentAlertKeys.current = alerts.map((alert) => alert.alertKey);

  const expandAlerts = useCallback((keys: string[]) => {
    const uniqueKeys = Array.from(new Set(keys));
    if (uniqueKeys.length === 0) return;

    setExpandedUntil((current) => {
      const next = { ...current };
      uniqueKeys.forEach((key) => { next[key] = Number.MAX_SAFE_INTEGER; });
      return next;
    });
  }, []);

  useEffect(() => {
    const nextKeys = alerts.map((alert) => alert.alertKey);
    const previousKeys = previousAlertKeys.current;
    const addedKeys = nextKeys.filter((key) => !previousKeys.includes(key));
    const removedKeys = previousKeys.filter((key) => !nextKeys.includes(key));

    if (removedKeys.length > 0) {
      setExpandedUntil((current) => Object.fromEntries(
        Object.entries(current).filter(([key]) => !removedKeys.includes(key)),
      ));
    }

    previousAlertKeys.current = nextKeys;
    if (addedKeys.length > 0) expandAlerts(addedKeys);
  }, [alertKeySignature, expandAlerts]);

  useEffect(() => {
    if (expandSignal <= 0) return;
    expandAlerts(currentAlertKeys.current);
  }, [expandSignal, expandAlerts]);

  useEffect(() => {
    const activeResources = alerts.map((alert) => alert.resource);
    onNotificationChange(Array.from(new Set(activeResources)));
  }, [alertKeySignature, onNotificationChange]);

  async function refill(resource: SupplyResource, candidate: Candidate, alertKey: string) {
    if (busyResource || resource === "fuel") return;

    setBusyResource(resource);
    setErrors((current) => ({ ...current, [resource]: undefined }));

    const rpcName = resource === "food" ? "unpack_ship_food" : "unpack_ship_water";

    try {
      const { data, error } = await supabase.rpc(rpcName, {
        p_good_code: candidate.item.good_code,
        p_quantity: candidate.packages,
      });

      if (error) {
        setErrors((current) => ({ ...current, [resource]: refillErrorMessage(error) }));
        if (String(error.message ?? "").includes("SHIP_NOT_IN_ACTIVE_LOCAL_FLIGHT")) onShipUpdated();
        return;
      }

      const result = data as { error?: string } | null;
      if (result?.error) {
        setErrors((current) => ({ ...current, [resource]: refillErrorMessage(result.error) }));
        if (result.error === "SHIP_NOT_IN_ACTIVE_LOCAL_FLIGHT") onShipUpdated();
        return;
      }

      setDismissedAlerts((current) => [...current, alertKey]);
      setLoadoutRevision((current) => current + 1);
      onShipUpdated();
    } catch (error) {
      setErrors((current) => ({ ...current, [resource]: refillErrorMessage(error) }));
    } finally {
      setBusyResource(null);
    }
  }

  const visibleAlerts = alerts.filter((alert) => expandedAlertKeys.includes(alert.alertKey));
  if (alerts.length === 0) return null;

  return (
    <aside className="supply-alert-stack" aria-label="Avisos de suministros" aria-live="polite">
      {visibleAlerts.length === 0 ? (
        <p className="supply-alert-stack__collapsed">Aviso pendiente</p>
      ) : null}
      {visibleAlerts.map(({ resource, current, maximum, candidate, alertKey }) => {
        const Icon = resourceIcons[resource];
        const percentage = Math.max(0, Math.round((current / maximum) * 100));
        const busy = busyResource === resource;

        return (
          <section
            className={"supply-alert supply-alert--" + resource}
            key={alertKey}
            role="alert"
          >
            <Icon className="supply-alert__icon" size={19} strokeWidth={1.8} aria-hidden="true" />
            <div className="supply-alert__body">
              <strong>Reserva de {resourceLabels[resource]} al {percentage} %</strong>
              <span>
                {resource === "fuel"
                  ? refueling
                    ? "Parada técnica activa. El combustible reservado está pasando al motor; el universo continúa su curso."
                    : candidate
                      ? candidate.item.name + " · " + formatDisplayNumber(candidate.packages) + " " + quantityUnitLabel(candidate.item.quantity_unit) + " disponibles para el repostaje técnico."
                      : "No hay combustible del mismo tipo en los tanques de reserva. El aviso permanece activo."
                  : candidate
                    ? candidate.item.name + " · hasta " + formatDisplayNumber(candidate.packages) + " " + quantityUnitLabel(candidate.item.quantity_unit) + " disponibles."
                    : "No hay suministros compatibles de " + resourceLabels[resource] + " en la bodega. El aviso se mantiene activo."}
              </span>
              {errors[resource] ? <p className="supply-alert__error">{errors[resource]}</p> : null}
              <div className="supply-alert__actions">
                {candidate && resource !== "fuel" ? (
                  <button
                    type="button"
                    className="supply-alert__refill"
                    disabled={busyResource !== null}
                    onClick={() => void refill(resource, candidate, alertKey)}
                  >
                    {busy ? <LoaderCircle size={13} className="supply-alert__spinner" /> : null}
                    {busy ? "Transfiriendo…" : "Recargar"}
                  </button>
                ) : null}
                <button
                  type="button"
                  className="supply-alert__cancel"
                  disabled={busy}
                  onClick={() => setDismissedAlerts((current) => [...current, alertKey])}
                >
                  <X size={12} />
                  Cancelar
                </button>
              </div>
            </div>
          </section>
        );
      })}
    </aside>
  );
}
