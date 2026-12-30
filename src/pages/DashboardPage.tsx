import { useCallback, useEffect, useRef, useState } from "react";
import {
  BookSearch,
  ClipboardList,
  Droplets,
  Fuel,
  Lighthouse,
  LogOut,
  MapPin,
  Orbit,
  PiggyBank,
  PlaneLanding,
  PlaneTakeoff,
  Rocket,
  Satellite,
  ShelvingUnit,
  Settings,
  Shield,
  Siren,
  Store,
  Utensils,
  UserRound,
  UserRoundGroup,
  Wrench,
} from "lucide-react";
import type { LucideIcon } from "lucide-react";
import { useNavigate } from "react-router-dom";
import { HangarPanel, type HangarView } from "../components/hangar/HangarPanel";
import { ModuleLoadingState } from "../components/ModuleLoadingState";
import { CarrierBoardingNotice } from "../components/carrier/CarrierBoardingNotice";
import { InterstellarJumpScreen } from "../components/carrier/InterstellarJumpScreen";
import { TravelAgency } from "../components/carrier/TravelAgency";
import { MarketPanel } from "../components/market/MarketPanel";
import { WorkshopPanel } from "../components/workshop/WorkshopPanel";
import { CrewPanel } from "../components/crew/CrewPanel";
import { ResearchPanel } from "../components/crew/ResearchPanel";
import { BankPanel } from "../components/bank/BankPanel";
import { MissionsPanel, type RescueMissionBoard } from "../components/missions/MissionsPanel";
import { ShipLoadoutPanel, type ShipRefillResource, type ShipRefillAvailability, type ShipFoodControls, type MdasModule, type WarehouseInventory } from "../components/ship/ShipLoadoutPanel";
import { ProbeManagementPanel } from "../components/ship/ProbeManagementPanel";
import { WarehousePanel } from "../components/ship/WarehousePanel";
import { ShipResourceGrid } from "../components/ship/ShipResourceGrid";
import { ShipIntegrityPanel, type ShipIntegrityModule, type ShipStorageDetails, type ShipCrewBerth } from "../components/ship/ShipIntegrityPanel";
import { ProbeReadyAlerts, type DeployedProbeStatus } from "../components/ship/ProbeReadyAlerts";
import { RescueMissionAlerts, type FoundRescueMissionAlert } from "../components/missions/RescueMissionAlerts";
import { EditProfileDialog } from "../components/profile/EditProfileDialog";
import { SettingsDialog } from "../components/settings/SettingsDialog";
import { useAuth } from "../hooks/useAuth";
import { useShip } from "../hooks/useShip";
import { useServerClock } from "../hooks/useServerClock";
import { formatFuelQuantity, shipResourcePercentage } from "../lib/shipResources";
import { formatDisplayNumber, formatDisplayPercentage } from "../lib/numberFormat";
import { supabase } from "../lib/supabase";
import { withWindowContext } from "../lib/navigation";
import { backendErrorMessage, isAuthOrRateLimitError } from "../lib/backendErrors";
import type { Database, InterstellarCarrierReservation, Planet, Tables } from "../types/database";
import {
  DEFAULT_NOTIFICATION_PREFERENCES,
  isProbeNotificationEnabled,
  readNotificationPreferences,
  writeNotificationPreferences,
  type NotificationPreferences,
} from "../lib/notificationPreferences";

type SectionId = "carrier" | "hangar" | "market" | "bank" | "workshop" | "crew" | "missions" | "research" | "ship";
type AppearanceTheme = "dark" | "light";

function readAppearanceTheme(): AppearanceTheme {
  try {
    return window.localStorage.getItem("spacetica:appearance:v1") === "light" ? "light" : "dark";
  } catch {
    return "dark";
  }
}
type TravelConfig = Tables<"planetary_travel_config">;
type PlanetaryTravel = Tables<"ship_planetary_travels">;
type InterplanetaryTravel = Tables<"ship_interplanetary_travels">;
type CarrierAgencyRoute = Database["public"]["Functions"]["get_interstellar_carrier_agency"]["Returns"][number];
type CarrierPortSignal = Pick<
  CarrierAgencyRoute,
  "carrier_id" | "origin_port_planet_name" | "phase" | "phase_started_at"
>;

function carrierPortSignalKey(signal: Pick<CarrierPortSignal, "carrier_id" | "phase" | "phase_started_at">): string {
  return [signal.carrier_id, signal.phase, signal.phase_started_at].join(":");
}

type CarrierSignalAcknowledgements = {
  seen: string[];
  dismissed: string[];
};

function carrierSignalStorageKey(userId: string): string {
  return `spacetica:carrier-port-signals:v1:${userId}`;
}

function readCarrierSignalAcknowledgements(userId: string): CarrierSignalAcknowledgements {
  try {
    const raw = window.localStorage.getItem(carrierSignalStorageKey(userId));
    if (!raw) return { seen: [], dismissed: [] };
    const parsed = JSON.parse(raw) as Partial<CarrierSignalAcknowledgements>;
    return {
      seen: Array.isArray(parsed.seen) ? parsed.seen.filter((key): key is string => typeof key === "string").slice(-500) : [],
      dismissed: Array.isArray(parsed.dismissed) ? parsed.dismissed.filter((key): key is string => typeof key === "string").slice(-500) : [],
    };
  } catch {
    return { seen: [], dismissed: [] };
  }
}

function writeCarrierSignalAcknowledgements(userId: string, state: CarrierSignalAcknowledgements): void {
  try {
    window.localStorage.setItem(carrierSignalStorageKey(userId), JSON.stringify({
      seen: state.seen.slice(-500),
      dismissed: state.dismissed.slice(-500),
    }));
  } catch {
    // Storage can be unavailable in private browsing or restricted environments.
  }
}

const EMPTY_RESCUE_MISSION_BOARD: RescueMissionBoard = {
  available_rescue_missions: [],
  active_rescue_missions: [],
  stranded_ship_position: null,
  rescue_probe_installed: false,
  rescue_targets: [],
  active_npc_rescue_missions: [],
};

type NavigationItem = {
  id: SectionId;
  label: string;
  icon: LucideIcon;
};

const navigationGroups: { label: string; items: NavigationItem[] }[] = [
  {
    label: "Quién soy",
    items: [
      { id: "ship", label: "Registro de la nave", icon: Rocket },
      { id: "crew", label: "Tripulación", icon: UserRoundGroup },
      { id: "research", label: "Investigación", icon: BookSearch },
    ],
  },
  {
    label: "Dónde estoy",
    items: [
      { id: "carrier", label: "Puerto galáctico", icon: Lighthouse },
      { id: "hangar", label: "Hangar", icon: Orbit },
    ],
  },
  {
    label: "Qué puedo hacer",
    items: [
      { id: "missions", label: "Misiones", icon: ClipboardList },
      { id: "market", label: "Mercado", icon: Store },
      { id: "workshop", label: "Taller", icon: Wrench },
      { id: "bank", label: "Banco", icon: PiggyBank },
    ],
  },
];

function formatAxisCoordinate(value: number): string {
  if (value === 0) return "A";
  return `${value < 0 ? "-" : ""}${String.fromCharCode(65 + Math.abs(value))}`;
}

function resourcePercentage(current: number, maximum: number): number {
  return shipResourcePercentage(current, maximum);
}



function ResourceIndicator({
  icon: Icon,
  label,
  current,
  maximum,
  detail,
  blinkBelowThreshold = false,
}: {
  icon: LucideIcon;
  label: string;
  current: number;
  maximum: number;
  detail?: string;
  blinkBelowThreshold?: boolean;
}) {
  const percentage = resourcePercentage(current, maximum);
  const formattedPercentage = formatDisplayPercentage(percentage);

  return (
    <div
      className={`port-resource ${percentage === 0 ? "port-resource--empty" : percentage >= 70 ? "port-resource--healthy" : percentage >= 30 ? "port-resource--warning" : "port-resource--critical"}${blinkBelowThreshold && percentage < 10 ? " port-resource--low" : ""}`}
      role="meter"
      aria-label={label}
      aria-valuemin={0}
      aria-valuemax={100}
      aria-valuenow={Number(percentage.toFixed(2))}
      title={`${label}: ${detail ?? `${formatDisplayNumber(current)} / ${formatDisplayNumber(maximum)}`}`}
    >
      <Icon size={14} strokeWidth={1.8} aria-hidden="true" />
      <span>{formattedPercentage} %</span>
    </div>
  );
}

function SectionIntro({
  eyebrow,
  title,
}: {
  eyebrow: string;
  title: string;
}) {
  return (
    <section className="port-section-intro">
      <p className="port-eyebrow">{eyebrow}</p>
      <h1>{title}</h1>
    </section>
  );
}

function carrierDisembarkErrorMessage(error: unknown): string {
  const message = error && typeof error === "object" && "message" in error
    ? String((error as { message?: unknown }).message ?? "")
    : typeof error === "string" ? error : "";
  if (isAuthOrRateLimitError(error)) {
    return backendErrorMessage(error, "");
  }
  if (message.includes("DISEMBARK_LOCKED_WITHIN_FINAL_FIVE_MINUTES")) {
    return "Desembarque bloqueado: faltan cinco minutos o menos para la salida.";
  }
  if (message.includes("CARRIER_HAS_DEPARTED")) return "El porta-naves ya ha iniciado el salto.";
  if (message.includes("PLAYER_IS_NOT_ONBOARD")) return "La nave ya no está embarcada.";
  if (message.includes("PASSENGER_SHIP_NOT_AT_DEPARTURE_PORT")) {
    return "La nave ya no está en el puerto de salida.";
  }
  return "No se pudo completar el desembarque. Vuelve a intentarlo.";
}

function travelErrorMessage(error: unknown): string {
  const message = error && typeof error === "object" && "message" in error
    ? String((error as { message?: unknown }).message ?? "")
    : typeof error === "string" ? error : "";
  if (isAuthOrRateLimitError(error)) {
    return backendErrorMessage(error, "");
  }
  if (message.includes("TRAVEL_RULES_NOT_CONFIGURED")) {
    return "El sistema de viaje todavía no tiene configuradas sus reglas de tiempo, velocidad y consumo.";
  }
  if (message.includes("INSUFFICIENT_FUEL") || message.includes("NO_FUEL_TO_MOVE")) {
    return "No queda combustible suficiente para iniciar el movimiento.";
  }
  if (message.includes("NO_FOOD_TO_MOVE")) return "La reserva de alimentos está agotada.";
  if (message.includes("NO_WATER_TO_MOVE")) return "La reserva de agua está agotada.";
  if (message.includes("NO_ACTIVE_TRIP")) {
    return "No hay un viaje planeta-planeta activo que detener.";
  }
  if (message.includes("TRIP_ALREADY_ARRIVED")) {
    return "La nave ya ha llegado al destino.";
  }
  if (message.includes("SHIP_ON_INTERSTELLAR_CARRIER")) {
    return "La nave está embarcada en un porta-naves y no puede detener este viaje.";
  }
  if (message.includes("SHIP_IN_INTERSTELLAR_WALKUP_QUEUE")) {
    return "La nave está en la fila de embarque y no puede detener este viaje.";
  }
  if (message.includes("REFUELING_STOP_IN_PROGRESS")) {
    return "La nave está realizando una parada de repostaje; espera a que termine antes de detener el viaje.";
  }
  if (message.includes("PLAYER_SHIP_NOT_FOUND") || message.includes("SHIP_NOT_FOUND")) {
    return "No se pudo localizar la nave asociada a esta sesión.";
  }
  if (message.includes("SHIP_ALREADY_IN_TRANSIT")) {
    return "La nave ya está realizando un viaje.";
  }
  if (message.includes("DESTINATION_IS_CURRENT_PLANET")) {
    return "La nave ya se encuentra en ese planeta.";
  }
  if (message.includes("DESTINATION_NOT_FOUND")) {
    return "El planeta seleccionado no pertenece al sistema actual.";
  }
  if (message.includes("SHIP_IN_INTERPLANETARY_SPACE") || message.includes("SHIP_ALREADY_IN_INTERPLANETARY_SPACE")) {
    return "La nave debe regresar al planeta antes de iniciar otro viaje.";
  }
  if (message.includes("SHIP_NOT_DOCKED_AT_PLANET")) {
    return "La nave debe estar acoplada a un planeta para despegar hacia una gradilla.";
  }
  if (message.includes("SHIP_NOT_IN_INTERPLANETARY_SPACE")) {
    return "La nave no se encuentra en una gradilla.";
  }
  if (message.includes("INVALID_INTERPLANETARY_COORDINATE")) {
    return "La coordenada seleccionada no es válida.";
  }
  return "No se pudo completar la maniobra de viaje. Vuelve a intentarlo.";
}

export function DashboardPage() {
  const { user, authRevision } = useAuth();
  const { ship, system, loading, error, refresh } = useShip();
  const { now, ready: serverClockReady, sync: syncServerClock } = useServerClock();
  const navigate = useNavigate();
  const [activeSection, setActiveSection] = useState<SectionId | null>("hangar");
  const [appearanceTheme, setAppearanceTheme] = useState<AppearanceTheme>(readAppearanceTheme);
  const [settingsOpen, setSettingsOpen] = useState(false);
  const [notificationPreferences, setNotificationPreferences] = useState<NotificationPreferences>(
    DEFAULT_NOTIFICATION_PREFERENCES,
  );
  const [notificationPreferencesOwnerId, setNotificationPreferencesOwnerId] = useState<string | null>(null);
  const [hasOwnedCrew, setHasOwnedCrew] = useState(false);

  useEffect(() => {
    document.documentElement.dataset.spaceticaTheme = appearanceTheme;
    document.documentElement.style.colorScheme = appearanceTheme;
    try {
      window.localStorage.setItem("spacetica:appearance:v1", appearanceTheme);
    } catch {
      // Keep the current in-memory theme when browser storage is unavailable.
    }
  }, [appearanceTheme]);

  useEffect(() => {
    if (!user?.id) {
      setNotificationPreferencesOwnerId(null);
      setNotificationPreferences(DEFAULT_NOTIFICATION_PREFERENCES);
      return;
    }
    setNotificationPreferences(readNotificationPreferences(user.id));
    setNotificationPreferencesOwnerId(user.id);
  }, [user?.id]);

  useEffect(() => {
    if (!user?.id || notificationPreferencesOwnerId !== user.id) return;
    writeNotificationPreferences(user.id, notificationPreferences);
  }, [user?.id, notificationPreferencesOwnerId, notificationPreferences]);

  const [shipStorageDetails, setShipStorageDetails] = useState<ShipStorageDetails>({
    cargo: { used_m3: 0, capacity_m3: 0 },
    liquid_tanks: [],
  });
  const [shipRefillAvailability, setShipRefillAvailability] = useState<ShipRefillAvailability>({ fuel: false, water: false });
  const registerShipRefillAvailability = useCallback((availability: ShipRefillAvailability) => {
    setShipRefillAvailability((current) => current.fuel === availability.fuel && current.water === availability.water ? current : availability);
  }, []);
  const shipRefillHandlerRef = useRef<((resource: ShipRefillResource) => Promise<string>) | null>(null);
  const registerShipRefillHandler = useCallback((handler: ((resource: ShipRefillResource) => Promise<string>) | null) => {
    shipRefillHandlerRef.current = handler;
  }, []);
  const handleShipRefill = useCallback((resource: ShipRefillResource) => {
    const handler = shipRefillHandlerRef.current;
    if (!handler) return Promise.reject(new Error("La configuración de recarga aún no está disponible."));
    return handler(resource);
  }, []);
  const [shipCrewRoster, setShipCrewRoster] = useState<ShipCrewBerth[]>([]);
  const handleShipStorageDetailsChange = useCallback((details: ShipStorageDetails) => {
    setShipStorageDetails((current) => JSON.stringify(current) === JSON.stringify(details) ? current : details);
  }, []);
  const [shipIntegrityModules, setShipIntegrityModules] = useState<ShipIntegrityModule[]>([]);
  const [shipProfileView, setShipProfileView] = useState<"profile" | "probes" | "warehouse">("profile");
  const [shipWarehouseInventory, setShipWarehouseInventory] = useState<WarehouseInventory | null>(null);
  const handleWarehouseInventoryChange = useCallback((inventory: WarehouseInventory | null) => {
    setShipWarehouseInventory((current) => (
      JSON.stringify(current) === JSON.stringify(inventory) ? current : inventory
    ));
  }, []);
  useEffect(() => {
    if (activeSection !== "ship") setShipProfileView("profile");
  }, [activeSection]);
  const [removableShipModuleIds, setRemovableShipModuleIds] = useState<string[]>([]);
  const moduleRemovalHandlerRef = useRef<((moduleId: string) => Promise<void>) | null>(null);
  const registerModuleRemoval = useCallback((
    moduleIds: string[],
    handler: ((moduleId: string) => Promise<void>) | null,
  ) => {
    setRemovableShipModuleIds(moduleIds);
    moduleRemovalHandlerRef.current = handler;
  }, []);
  const handleShipModuleRemoval = useCallback((moduleId: string) => {
    const handler = moduleRemovalHandlerRef.current;
    if (handler) void handler(moduleId);
  }, []);

  const moduleUpgradeHandlerRef = useRef<((moduleId: string, upgradeCode: string) => Promise<string | null>) | null>(null);
  const registerModuleUpgradeHandler = useCallback((
    handler: ((moduleId: string, upgradeCode: string) => Promise<string | null>) | null,
  ) => {
    moduleUpgradeHandlerRef.current = handler;
  }, []);
  const handleShipModuleUpgrade = useCallback((moduleId: string, upgradeCode: string) => {
    const handler = moduleUpgradeHandlerRef.current;
    return handler
      ? handler(moduleId, upgradeCode)
      : Promise.resolve("La configuración de actualizaciones todavía se está cargando.");
  }, []);
  const [shipMdasModules, setShipMdasModules] = useState<MdasModule[]>([]);
  const handleShipModulesChange = useCallback((modules: ShipIntegrityModule[]) => {
    setShipIntegrityModules((current) => (
      JSON.stringify(current) === JSON.stringify(modules) ? current : modules
    ));
  }, []);
  useEffect(() => {
    if (activeSection !== "ship" || !ship?.id) return;
    let active = true;
    const loadCrewRoster = async () => {
      const { data, error: rosterError } = await supabase.rpc("get_recruitment_agency");
      if (!active) return;
      if (rosterError || !data || typeof data !== "object") {
        setShipCrewRoster([]);
        return;
      }
      const roster = (data as { crew_members?: Array<{ class_code: string; status: string }> }).crew_members ?? [];
      setShipCrewRoster(roster.filter((member) => member.status === "onboard"));
    };
    void loadCrewRoster();
    return () => { active = false; };
  }, [activeSection, ship?.id]);

  const [installedModuleFamilies, setInstalledModuleFamilies] = useState<string[]>([]);
  const [moduleFamiliesLoadedForShipId, setModuleFamiliesLoadedForShipId] = useState<string | null>(null);
  const [activeCrewCount, setActiveCrewCount] = useState<number | null>(null);
  const [hangarView, setHangarView] = useState<HangarView>("planetary");
  const [planets, setPlanets] = useState<Planet[]>([]);
  const [travelConfig, setTravelConfig] = useState<TravelConfig | null>(null);
  const [activeTravel, setActiveTravel] = useState<PlanetaryTravel | null>(null);
  const [interplanetaryTravel, setInterplanetaryTravel] = useState<InterplanetaryTravel | null>(null);
  const [interplanetaryDriftStartedAt, setInterplanetaryDriftStartedAt] = useState<string | null>(null);
  const [interplanetaryDriftCoordinate, setInterplanetaryDriftCoordinate] = useState<string | null>(null);
  const [interplanetaryDriftSide, setInterplanetaryDriftSide] = useState<string | null>(null);
  const [planetaryDriftStartedAt, setPlanetaryDriftStartedAt] = useState<string | null>(null);
  const [hangarLoading, setHangarLoading] = useState(false);
  const [startingTravel, setStartingTravel] = useState(false);
  const [stoppingTravel, setStoppingTravel] = useState(false);
  const [startingInterplanetaryTravel, setStartingInterplanetaryTravel] = useState(false);
  const [returningInterplanetaryTravel, setReturningInterplanetaryTravel] = useState(false);
  const [travelError, setTravelError] = useState<string | null>(null);
  const [carrierReservation, setCarrierReservation] = useState<InterstellarCarrierReservation | null>(null);
  const [carrierReservationShipId, setCarrierReservationShipId] = useState<string | null>(null);
  const currentCarrierReservation = carrierReservationShipId === ship?.id ? carrierReservation : null;
  const carrierReservationReadyForCurrentShip = Boolean(ship?.id && carrierReservationShipId === ship.id);
  const [carrierPortSignals, setCarrierPortSignals] = useState<CarrierPortSignal[]>([]);
  const [seenCarrierSignalKeys, setSeenCarrierSignalKeys] = useState<string[]>([]);
  const [dismissedCarrierSignalKeys, setDismissedCarrierSignalKeys] = useState<string[]>([]);
  const [restoredSeenCarrierSignalKeys, setRestoredSeenCarrierSignalKeys] = useState<string[]>([]);
  const [carrierSignalStorageOwnerId, setCarrierSignalStorageOwnerId] = useState<string | null>(null);
  const carrierSignalStorageReady = Boolean(user?.id && carrierSignalStorageOwnerId === user.id);
  const [carrierDisembarkBusy, setCarrierDisembarkBusy] = useState(false);
  const [carrierDisembarkError, setCarrierDisembarkError] = useState<string | null>(null);
  const [profileDialogOpen, setProfileDialogOpen] = useState(false);
  const [rescueBoard, setRescueBoard] = useState<RescueMissionBoard>(EMPTY_RESCUE_MISSION_BOARD);
  const [rescueBoardShipId, setRescueBoardShipId] = useState<string | null>(null);
  const [foundRescueNotifications, setFoundRescueNotifications] = useState<FoundRescueMissionAlert[]>([]);
  useEffect(() => {
    setFoundRescueNotifications([]);
  }, [ship?.id]);
  const handleRescueDiscovered = useCallback((mission: FoundRescueMissionAlert) => {
    setFoundRescueNotifications((current) => [
      ...current.filter((item) => item.id !== mission.id),
      mission,
    ]);
  }, []);
  const handleOpenFoundRescue = useCallback((missionId: string) => {
    setFoundRescueNotifications((current) => current.filter((mission) => mission.id !== missionId));
    setActiveSection("ship");
    setShipProfileView("probes");
  }, []);

  const currentRescueBoard = rescueBoardShipId === ship?.id ? rescueBoard : EMPTY_RESCUE_MISSION_BOARD;
  const handleRescueBoardChanged = useCallback((nextBoard: RescueMissionBoard) => {
    setRescueBoard(nextBoard);
    setRescueBoardShipId(ship?.id ?? null);
  }, [ship?.id]);

  const fetchRescueBoard = useCallback(async (): Promise<RescueMissionBoard | null> => {
    const { data, error: rescueBoardError } = await supabase.rpc("get_ship_rescue_missions_board");
    if (rescueBoardError) return null;
    const nextBoard = data as unknown as RescueMissionBoard | null;
    return {
      available_rescue_missions: nextBoard?.available_rescue_missions ?? [],
      active_rescue_missions: nextBoard?.active_rescue_missions ?? [],
      stranded_ship_position: nextBoard?.stranded_ship_position ?? null,
      rescue_probe_installed: nextBoard?.rescue_probe_installed ?? false,
      rescue_targets: nextBoard?.rescue_targets ?? [],
      active_npc_rescue_missions: nextBoard?.active_npc_rescue_missions ?? [],
    };
  }, []);
  const [viewedRescueMissionIds, setViewedRescueMissionIds] = useState<string[]>([]);
  const [viewedRescueMissionOwnerId, setViewedRescueMissionOwnerId] = useState<string | null>(null);
  const currentViewedRescueMissionIds = viewedRescueMissionOwnerId === user?.id ? viewedRescueMissionIds : [];
  const [deployedProbeStatuses, setDeployedProbeStatuses] = useState<DeployedProbeStatus[]>([]);
  const [shipFoodControls, setShipFoodControls] = useState<ShipFoodControls | null>(null);
  const handleProbeStatusChange = useCallback((probes: DeployedProbeStatus[]) => {
    setDeployedProbeStatuses((current) => (
      JSON.stringify(current) === JSON.stringify(probes) ? current : probes
    ));
  }, []);
  const notificationReadyProbeStatuses = deployedProbeStatuses.filter((probe) => (
    probe.ready && isProbeNotificationEnabled(notificationPreferences.probes, probe.stop_reason)
  ));
  const visibleCarrierPortSignals = carrierPortSignals.filter((signal) => (
    !dismissedCarrierSignalKeys.includes(carrierPortSignalKey(signal))
  ));
  const unreadCarrierPortSignals = visibleCarrierPortSignals.filter((signal) => (
    !seenCarrierSignalKeys.includes(carrierPortSignalKey(signal))
  ));
  const carrierNoticeSignals = visibleCarrierPortSignals.filter((signal) => (
    !restoredSeenCarrierSignalKeys.includes(carrierPortSignalKey(signal))
  ));
  const dismissCarrierPortSignals = useCallback((keys: string[]) => {
    setDismissedCarrierSignalKeys((current) => Array.from(new Set([...current, ...keys])).slice(-500));
  }, []);
  const unseenRescueMissions = currentRescueBoard.available_rescue_missions.filter(
    (mission) => !currentViewedRescueMissionIds.includes(mission.id),
  );
  const hasUnseenRescueMissions = unseenRescueMissions.length > 0;
  const crewAccessAtJumpPort = Boolean(
    ship
    && system
    && !hangarLoading
    && !activeTravel
    && interplanetaryTravel?.completed_at !== null
    && ship.space_x === null
    && ship.space_y === null
    && ship.local_zone_trip_id === null
      && ship.local_zone_planetary_trip_id === null
    && ship.local_zone_side === null
    && ship.local_zone_coordinate === null
    && ship.planet_number === system.jump_port_planet
  );

  useEffect(() => {
    if (!user?.id) {
      setHasOwnedCrew(false);
      return;
    }
    const playerId: string = user.id;

    let active = true;
    setHasOwnedCrew(false);

    async function loadCrewAvailability() {
      try {
        const { data, error: crewError } = await supabase
          .from("crew_members")
          .select("id")
          .eq("owner_player_id", playerId)
          .limit(1)
          .maybeSingle();

        if (active && !crewError) setHasOwnedCrew(Boolean(data));
      } catch {
        // The crew panel reconciles availability when its own data is loaded.
      }
    }

    void loadCrewAvailability();
    return () => {
      active = false;
    };
  }, [user?.id]);

  const refreshActiveCrewCount = useCallback(async () => {
    if (!ship?.id) {
      setActiveCrewCount(null);
      return;
    }

    try {
      const { count, error: crewCountError } = await supabase
        .from("crew_members")
        .select("id", { count: "exact", head: true })
        .eq("assigned_ship_id", ship.id)
        .eq("status", "onboard");

      if (!crewCountError) setActiveCrewCount(1 + (count ?? 0));
    } catch {
      // Preserve the last valid count if a transient read fails.
    }
  }, [ship?.id]);

  const refreshInstalledModuleFamilies = useCallback(async () => {
    if (!ship?.id) {
      setInstalledModuleFamilies([]);
      setModuleFamiliesLoadedForShipId(null);
      return;
    }

    const { data, error: loadoutError } = await supabase.rpc("get_ship_loadout");
    if (loadoutError) return;

    const loadout = data as { modules?: Array<{ family?: unknown }> } | null;
    const families = Array.isArray(loadout?.modules)
      ? Array.from(new Set(
          loadout.modules
            .map((module) => module.family)
            .filter((family): family is string => typeof family === "string"),
        ))
      : [];

    setInstalledModuleFamilies(families);
    setModuleFamiliesLoadedForShipId(ship.id);
  }, [ship?.id]);

  useEffect(() => {
    void refreshInstalledModuleFamilies();
  }, [refreshInstalledModuleFamilies]);

  const moduleFamiliesReady = Boolean(ship?.id && moduleFamiliesLoadedForShipId === ship.id);
  const hasResearchModule = moduleFamiliesReady && installedModuleFamilies.includes("research");
  const hasFabricationModule = moduleFamiliesReady && installedModuleFamilies.includes("fabrication");

  const handleShipLoadoutUpdated = useCallback(() => {
    refresh();
    void refreshInstalledModuleFamilies();
    void fetchRescueBoard().then((nextBoard) => {
      if (nextBoard) handleRescueBoardChanged(nextBoard);
    });
  }, [refresh, refreshInstalledModuleFamilies, fetchRescueBoard, handleRescueBoardChanged]);

  useEffect(() => {
    void refreshActiveCrewCount();
  }, [refreshActiveCrewCount]);

  const handleCrewTransactionComplete = useCallback(() => {
    refresh();
    void refreshActiveCrewCount();
  }, [refresh, refreshActiveCrewCount]);

  useEffect(() => {
    if (activeSection === "crew" && !crewAccessAtJumpPort && !hasOwnedCrew) {
      setActiveSection("hangar");
    }
  }, [activeSection, crewAccessAtJumpPort, hasOwnedCrew]);

  useEffect(() => {
    if (activeSection === "research" && moduleFamiliesReady && !hasResearchModule) {
      setActiveSection("hangar");
    }
  }, [activeSection, moduleFamiliesReady, hasResearchModule]);

  useEffect(() => {
    if (!user?.id) {
      setCarrierSignalStorageOwnerId(null);
      setSeenCarrierSignalKeys([]);
      setDismissedCarrierSignalKeys([]);
      setRestoredSeenCarrierSignalKeys([]);
      return;
    }
    const restored = readCarrierSignalAcknowledgements(user.id);
    setSeenCarrierSignalKeys(restored.seen);
    setDismissedCarrierSignalKeys(restored.dismissed);
    setRestoredSeenCarrierSignalKeys(restored.seen);
    setCarrierSignalStorageOwnerId(user.id);
  }, [user?.id]);

  useEffect(() => {
    if (!user?.id || carrierSignalStorageOwnerId !== user.id) return;
    writeCarrierSignalAcknowledgements(user.id, {
      seen: seenCarrierSignalKeys,
      dismissed: dismissedCarrierSignalKeys,
    });
  }, [user?.id, carrierSignalStorageOwnerId, seenCarrierSignalKeys, dismissedCarrierSignalKeys]);

  useEffect(() => {
    if (activeSection !== "carrier" || !carrierSignalStorageReady) return;
    const keys = carrierPortSignals
      .filter((signal) => !dismissedCarrierSignalKeys.includes(carrierPortSignalKey(signal)))
      .map(carrierPortSignalKey);
    if (keys.length === 0) return;
    setSeenCarrierSignalKeys((current) => {
      const next = new Set([...current, ...keys]);
      return next.size === current.length ? current : Array.from(next).slice(-500);
    });
  }, [activeSection, carrierPortSignals, dismissedCarrierSignalKeys, carrierSignalStorageReady]);

  useEffect(() => {
    if (!loading && !error && !ship) {
      navigate(withWindowContext("/create-ship"), { replace: true });
    }
  }, [loading, error, ship, navigate]);

  useEffect(() => {
    if (!ship) return;

    let active = true;
    const channel = supabase
      .channel("ship-runtime:" + ship.id)
      .on(
        "postgres_changes",
        {
          event: "UPDATE",
          schema: "public",
          table: "ships",
          filter: "id=eq." + ship.id,
        },
        () => {
          if (active) refresh();
        },
      )
      .subscribe((status) => {
        if (status === "SUBSCRIBED" && active) refresh();
      });

    const onVisibilityChange = () => {
      if (document.visibilityState === "visible") refresh();
    };
    document.addEventListener("visibilitychange", onVisibilityChange);

    return () => {
      active = false;
      document.removeEventListener("visibilitychange", onVisibilityChange);
      void supabase.removeChannel(channel);
    };
  }, [ship?.id, refresh, authRevision]);

  useEffect(() => {
    if (!ship || !system || !user) {
      setRescueBoard(EMPTY_RESCUE_MISSION_BOARD);
      setRescueBoardShipId(null);
      return;
    }

    const shipId = ship.id;
    let active = true;
    let syncing = false;

    async function syncRescueSignals() {
      if (!active || syncing || document.visibilityState !== "visible") return;
      syncing = true;

      try {
        const nextBoard = await fetchRescueBoard();
        if (!active || !nextBoard) return;
        handleRescueBoardChanged(nextBoard);
      } catch {
        // Keep the last valid signal board and retry on the next visible refresh.
      } finally {
        syncing = false;
      }
    }

    void syncRescueSignals();
    const timer = window.setInterval(() => { void syncRescueSignals(); }, 15_000);
    const onVisibilityChange = () => {
      if (document.visibilityState === "visible") void syncRescueSignals();
    };
    document.addEventListener("visibilitychange", onVisibilityChange);

    return () => {
      active = false;
      window.clearInterval(timer);
      document.removeEventListener("visibilitychange", onVisibilityChange);
    };
  }, [
    ship?.id,
    ship?.fuel,
    ship?.space_x,
    ship?.space_y,
    ship?.local_zone_side,
    ship?.local_zone_coordinate,
    ship?.local_zone_trip_id,
    system?.x,
    system?.y,
    system?.z,
    user?.id,
    authRevision,
    fetchRescueBoard,
    handleRescueBoardChanged,
  ]);

  useEffect(() => {
    if (!ship || Number(ship.fuel) > 0) return;

    const hasActiveTravel = Boolean(
      activeTravel || interplanetaryTravel?.completed_at === null,
    );
    if (hasActiveTravel) return;

    const isInPlanetaryOrbit = ship.space_x !== null && ship.space_y !== null;
    const isInInterplanetaryGrid = Boolean(
      ship.local_zone_side && ship.local_zone_coordinate,
    );
    const isDockedAtPlanet = ship.space_x === null
      && ship.space_y === null
      && ship.local_zone_side === null
      && ship.local_zone_coordinate === null
      && ship.local_zone_trip_id === null
      && ship.local_zone_planetary_trip_id === null;

    if (isInPlanetaryOrbit || isInInterplanetaryGrid) {
      setHangarView("zones");
    } else if (isDockedAtPlanet) {
      // The drift processor has landed the ship and cleared its orbital/grid position.
      setHangarView("planetary");
    }
  }, [
    ship?.fuel,
    ship?.space_x,
    ship?.space_y,
    ship?.local_zone_side,
    ship?.local_zone_coordinate,
    ship?.local_zone_trip_id,
    ship?.local_zone_planetary_trip_id,
    activeTravel?.id,
    interplanetaryTravel?.completed_at,
    currentRescueBoard.stranded_ship_position?.coordinate,
  ]);

  useEffect(() => {
    if (activeSection !== "missions" || !user?.id || currentRescueBoard.available_rescue_missions.length === 0) return;
    setViewedRescueMissionOwnerId(user.id);
    setViewedRescueMissionIds((current) => {
      const next = new Set(current);
      currentRescueBoard.available_rescue_missions.forEach((mission) => next.add(mission.id));
      return next.size === current.length ? current : Array.from(next);
    });
  }, [activeSection, currentRescueBoard, user?.id]);

  useEffect(() => {
    if (!ship || !user) {
      setCarrierReservation(null);
      setCarrierReservationShipId(null);
      return;
    }

    const shipId = ship.id;
    let active = true;
    let syncing = false;
    let syncPending = false;
    let authBlocked = false;
    let lastActiveReservationId: string | null = null;

    async function syncCarrierReservation() {
      if (!active || authBlocked || document.visibilityState !== "visible") return;
      if (syncing) {
        syncPending = true;
        return;
      }
      syncing = true;

      try {
        const { data, error: reservationError } = await supabase
          .from("interstellar_carrier_reservations")
          .select("*")
          .eq("ship_id", shipId)
          .in("status", ["reserved", "boarded", "in_transit"])
          .order("reserved_at", { ascending: false })
          .limit(1)
          .maybeSingle();

        if (!active) return;

        if (reservationError) {
          if (isAuthOrRateLimitError(reservationError)) authBlocked = true;
          return;
        }

        if (!data && lastActiveReservationId) {
          lastActiveReservationId = null;
          refresh();
        } else if (data) {
          lastActiveReservationId = data.id;
        }
        setCarrierReservation(data);
        setCarrierReservationShipId(shipId);
        if (!data) setCarrierDisembarkError(null);
      } finally {
        syncing = false;
        if (syncPending && active && !authBlocked && document.visibilityState === "visible") {
          syncPending = false;
          void syncCarrierReservation();
        }
      }
    }

    const channel = supabase
      .channel("carrier-reservation:" + shipId)
      .on(
        "postgres_changes",
        {
          event: "*",
          schema: "public",
          table: "interstellar_carrier_reservations",
          filter: "ship_id=eq." + shipId,
        },
        () => {
          if (active) void syncCarrierReservation();
        },
      )
      .subscribe((status) => {
        if (status === "SUBSCRIBED" && active) void syncCarrierReservation();
      });

    const onVisibilityChange = () => {
      if (document.visibilityState === "visible") void syncCarrierReservation();
    };
    document.addEventListener("visibilitychange", onVisibilityChange);

    return () => {
      active = false;
      document.removeEventListener("visibilitychange", onVisibilityChange);
      void supabase.removeChannel(channel);
    };
  }, [ship?.id, user?.id, refresh, authRevision]);

  useEffect(() => {
    if (!ship || !system || !user) {
      setCarrierPortSignals([]);
      return;
    }
    if (!carrierSignalStorageReady) return;

    const currentSystem = { x: system.x, y: system.y, z: system.z };
    let active = true;
    let syncing = false;
    let syncPending = false;

    async function syncCarrierPortSignals() {
      if (!active || document.visibilityState !== "visible") return;
      if (syncing) {
        syncPending = true;
        return;
      }
      syncing = true;

      try {
        if (currentCarrierReservation?.status === "boarded" || currentCarrierReservation?.status === "in_transit") {
          setCarrierPortSignals([]);
          return;
        }

        const { data, error: agencyError } = await supabase.rpc("get_interstellar_carrier_agency");
        if (!active || agencyError || !data) return;

        const nextSignals = (data as unknown as CarrierAgencyRoute[])
          .filter((route) => (
            route.is_current_port
            && (
              route.phase === "last_call"
              || (route.phase === "loading" && !route.availability_is_next_cycle)
            )
          ))
          .map((route) => ({
            carrier_id: route.carrier_id,
            origin_port_planet_name: route.origin_port_planet_name,
            phase: route.phase,
            phase_started_at: route.phase_started_at,
          }))
          .sort((left, right) => (
            Number(right.phase === "last_call") - Number(left.phase === "last_call")
            || Date.parse(left.phase_started_at) - Date.parse(right.phase_started_at)
          ));

        if (active) setCarrierPortSignals(nextSignals);
      } catch {
        // Retain the last valid signals and retry on the next carrier event or visibility change.
      } finally {
        syncing = false;
        if (syncPending && active && document.visibilityState === "visible") {
          syncPending = false;
          void syncCarrierPortSignals();
        }
      }
    }

    function handleCarrierChange(payload: { new: unknown }) {
      const carrier = payload.new as {
        a_x: number;
        a_y: number;
        a_z: number;
        b_x: number;
        b_y: number;
        b_z: number;
      };
      const touchesCurrentSystem = (
        carrier.a_x === currentSystem.x
        && carrier.a_y === currentSystem.y
        && carrier.a_z === currentSystem.z
      ) || (
        carrier.b_x === currentSystem.x
        && carrier.b_y === currentSystem.y
        && carrier.b_z === currentSystem.z
      );

      if (touchesCurrentSystem) void syncCarrierPortSignals();
    }

    const channel = supabase
      .channel("carrier-port-signals:" + currentSystem.x + ":" + currentSystem.y + ":" + currentSystem.z)
      .on(
        "postgres_changes",
        {
          event: "UPDATE",
          schema: "public",
          table: "interstellar_carriers",
          filter: "a_x=eq." + currentSystem.x,
        },
        handleCarrierChange,
      )
      .on(
        "postgres_changes",
        {
          event: "UPDATE",
          schema: "public",
          table: "interstellar_carriers",
          filter: "b_x=eq." + currentSystem.x,
        },
        handleCarrierChange,
      )
      .subscribe((status) => {
        if (status === "SUBSCRIBED" && active) void syncCarrierPortSignals();
      });

    const onVisibilityChange = () => {
      if (document.visibilityState === "visible") void syncCarrierPortSignals();
    };
    document.addEventListener("visibilitychange", onVisibilityChange);
    void syncCarrierPortSignals();
    // Server state defines expiry; this interval only refreshes it if a Realtime event is missed.
    const refreshTimer = window.setInterval(() => { void syncCarrierPortSignals(); }, 15_000);

    return () => {
      active = false;
      window.clearInterval(refreshTimer);
      document.removeEventListener("visibilitychange", onVisibilityChange);
      void supabase.removeChannel(channel);
    };
  }, [
    ship?.id,
    system?.x,
    system?.y,
    system?.z,
    user?.id,
    currentCarrierReservation?.status,
    carrierSignalStorageReady,
    authRevision,
  ]);

  useEffect(() => {
    let active = true;

    async function loadHangarState() {
      if (!ship || !system) return;

      setHangarLoading(true);
      setTravelError(null);
      void syncServerClock();

      const [planetResult, configResult, travelResult, localTravelResult, shipZoneResult, planetaryDriftResult, interplanetaryDriftResult] = await Promise.all([
        supabase
          .from("planets")
          .select("*")
          .eq("system_x", system.x)
          .eq("system_y", system.y)
          .eq("system_z", system.z)
          .order("planet_number"),
        supabase
          .from("planetary_travel_config")
          .select("*")
          .eq("singleton", true)
          .maybeSingle(),
        supabase
          .from("ship_planetary_travels")
          .select("*")
          .eq("ship_id", ship.id)
          .is("completed_at", null)
          .maybeSingle(),
        supabase
          .from("ship_interplanetary_travels")
          .select("*")
          .eq("ship_id", ship.id)
          .is("completed_at", null)
          .maybeSingle(),
        supabase
          .from("ships")
          .select("fuel, space_x, space_y, local_zone_trip_id, local_zone_planetary_trip_id, local_zone_side, local_zone_coordinate")
          .eq("id", ship.id)
          .maybeSingle(),
        supabase
          .from("ship_planetary_travels")
          .select("completed_at")
          .eq("ship_id", ship.id)
          .eq("status", "out_of_fuel")
          .not("completed_at", "is", null)
          .order("completed_at", { ascending: false })
          .limit(1)
          .maybeSingle(),
        supabase
          .from("ship_interplanetary_travels")
          .select("status, completed_at, departed_at, coordinate, side")
          .eq("ship_id", ship.id)
          .not("completed_at", "is", null)
          .order("departed_at", { ascending: false })
          .limit(1)
          .maybeSingle(),
      ]);

      if (!active) return;

      if (planetResult.error
        || configResult.error || travelResult.error || localTravelResult.error || shipZoneResult.error) {
        setPlanets([]);
        setTravelConfig(null);
        setPlanetaryDriftStartedAt(null);
        setInterplanetaryDriftStartedAt(null);
        setInterplanetaryDriftCoordinate(null);
        setInterplanetaryDriftSide(null);
        setActiveTravel(null);
        setInterplanetaryTravel(null);
        setTravelError(
          planetResult.error?.message
            ?? configResult.error?.message
            ?? travelResult.error?.message
            ?? localTravelResult.error?.message
            ?? shipZoneResult.error?.message
            ?? "No se pudo cargar el estado del hangar.",
        );
      } else {
        let savedZoneTrip: InterplanetaryTravel | null = localTravelResult.data;
        if (!savedZoneTrip && shipZoneResult.data?.local_zone_trip_id) {
          const { data: storedTrip, error: storedTripError } = await supabase
            .from("ship_interplanetary_travels")
            .select("*")
            .eq("id", shipZoneResult.data.local_zone_trip_id)
            .maybeSingle();
          if (!active) return;
          if (storedTripError || !storedTrip) {
            setTravelError(
              storedTripError?.message ?? "No se pudo recuperar el registro del desplazamiento interplanetario.",
            );
            savedZoneTrip = null;
          } else {
            savedZoneTrip = storedTrip;
          }
        }

        setPlanets(planetResult.data ?? []);
        setTravelConfig(configResult.data);
        setPlanetaryDriftStartedAt(
          planetaryDriftResult.error ? null : planetaryDriftResult.data?.completed_at ?? null,
        );
        const interplanetaryDrift = interplanetaryDriftResult.error
          || interplanetaryDriftResult.data?.status !== "out_of_fuel"
          || (savedZoneTrip?.status === "out_of_fuel" && savedZoneTrip.completed_at === null)
          ? null
          : interplanetaryDriftResult.data;
        setInterplanetaryDriftStartedAt(interplanetaryDrift?.completed_at ?? null);
        setInterplanetaryDriftCoordinate(interplanetaryDrift?.coordinate ?? null);
        setInterplanetaryDriftSide(interplanetaryDrift?.side ?? null);
        setActiveTravel(travelResult.data);
        setInterplanetaryTravel(savedZoneTrip);
        const hasSavedZonePosition = Boolean(
          shipZoneResult.data?.local_zone_side && shipZoneResult.data?.local_zone_coordinate,
        );
        const hasRecentInterplanetaryDrift = Boolean(
          interplanetaryDrift
          && Number(shipZoneResult.data?.fuel) <= 0
          && !travelResult.data
          && interplanetaryDrift.completed_at
          && now < Date.parse(interplanetaryDrift.completed_at) + 3 * 60 * 60 * 1000,
        );
        const isDockedWithNoFuel = Number(shipZoneResult.data?.fuel) <= 0
          && !travelResult.data
          && !localTravelResult.data
          && shipZoneResult.data?.space_x === null
          && shipZoneResult.data?.space_y === null
          && shipZoneResult.data?.local_zone_trip_id === null
          && shipZoneResult.data?.local_zone_planetary_trip_id === null
          && shipZoneResult.data?.local_zone_side === null
          && shipZoneResult.data?.local_zone_coordinate === null;
        if (isDockedWithNoFuel) {
          setHangarView("planetary");
        } else if (
          localTravelResult.data
          || hasSavedZonePosition
          || shipZoneResult.data?.local_zone_trip_id
          || shipZoneResult.data?.local_zone_planetary_trip_id
          || hasRecentInterplanetaryDrift
        ) {
          setHangarView("zones");
        }
        if (!shipZoneResult.data?.local_zone_trip_id || savedZoneTrip) {
          setTravelError(null);
        }
      }

      setHangarLoading(false);
    }

    void loadHangarState();
    return () => { active = false; };
  }, [
    ship?.id,
    system?.x,
    system?.y,
    system?.z,
    refresh,
  ]);

  useEffect(() => {
    if (
      interplanetaryTravel
      && interplanetaryTravel.status === "out_of_fuel"
      && interplanetaryTravel.completed_at !== null
      && ship
      && ship.local_zone_trip_id === null
      && ship.local_zone_planetary_trip_id === null
      && ship.local_zone_side === null
      && ship.local_zone_coordinate === null
    ) {
      setHangarView("planetary");
    }
  }, [
    interplanetaryTravel?.id,
    interplanetaryTravel?.status,
    interplanetaryTravel?.completed_at,
    ship?.local_zone_trip_id,
    ship?.local_zone_planetary_trip_id,
    ship?.local_zone_side,
    ship?.local_zone_coordinate,
  ]);

  useEffect(() => {
    if (!activeTravel) return;

    const tripId = activeTravel.id;
    let active = true;
    let syncing = false;

    function applyTrip(trip: PlanetaryTravel) {
      if (!active) return;

      if (trip.completed_at !== null) {
        if (trip.status === "out_of_fuel") {
          setPlanetaryDriftStartedAt(trip.completed_at);
        }
        setTravelError(
          trip.status === "out_of_fuel"
            ? "La nave agotó el combustible y quedó detenida en el espacio."
            : null,
        );
        setActiveTravel(null);
      } else {
        setActiveTravel(trip);
        setTravelError(null);
      }

      refresh();
    }

    async function reconcileTravel() {
      if (!active || syncing || document.visibilityState !== "visible") return;
      syncing = true;

      const tripResult = await supabase
        .from("ship_planetary_travels")
        .select("*")
        .eq("id", tripId)
        .maybeSingle();

      if (!active) {
        syncing = false;
        return;
      }

      const requestError = tripResult.error;
      if (requestError) {
        setTravelError(travelErrorMessage(requestError));
        syncing = false;
        return;
      }

      if (tripResult.data) {
        applyTrip(tripResult.data as PlanetaryTravel);
      } else {
        setActiveTravel(null);
        refresh();
      }

      syncing = false;
    }

    const channel = supabase
      .channel("ship-planetary-travel:" + tripId)
      .on(
        "postgres_changes",
        {
          event: "UPDATE",
          schema: "public",
          table: "ship_planetary_travels",
          filter: "id=eq." + tripId,
        },
        (payload) => applyTrip(payload.new as PlanetaryTravel),
      )
      .subscribe((status) => {
        if (status === "SUBSCRIBED") void reconcileTravel();
      });

    const onVisibilityChange = () => {
      if (document.visibilityState === "visible") void reconcileTravel();
    };
    document.addEventListener("visibilitychange", onVisibilityChange);

    return () => {
      active = false;
      document.removeEventListener("visibilitychange", onVisibilityChange);
      void supabase.removeChannel(channel);
    };
  }, [activeTravel?.id, refresh, authRevision]);

  useEffect(() => {
    if (!interplanetaryTravel || interplanetaryTravel.completed_at !== null) return;

    const tripId = interplanetaryTravel.id;
    let active = true;
    let syncing = false;

    function applyTrip(trip: InterplanetaryTravel) {
      if (!active) return;

      if (trip.completed_at !== null) {
        const stranded = trip.status === "out_of_fuel";
        setInterplanetaryDriftStartedAt(stranded ? trip.completed_at : null);
        setInterplanetaryDriftCoordinate(stranded ? trip.coordinate : null);
        setInterplanetaryDriftSide(stranded ? trip.side : null);
      }

      if (trip.completed_at !== null
        && trip.direction === "returning"
        && trip.status === "arrived") {
        setInterplanetaryTravel(null);
        setHangarView("planetary");
      } else {
        setInterplanetaryTravel(trip);
        setHangarView("zones");
      }

      setTravelError(null);
      refresh();
    }

    async function reconcileTravel() {
      if (!active || syncing || document.visibilityState !== "visible") return;
      syncing = true;

      const tripResult = await supabase
        .from("ship_interplanetary_travels")
        .select("*")
        .eq("id", tripId)
        .maybeSingle();

      if (!active) {
        syncing = false;
        return;
      }

      const requestError = tripResult.error;
      if (requestError) {
        setTravelError(travelErrorMessage(requestError));
        syncing = false;
        return;
      }

      if (tripResult.data) {
        applyTrip(tripResult.data as InterplanetaryTravel);
      }

      syncing = false;
    }

    const channel = supabase
      .channel("ship-interplanetary-travel:" + tripId)
      .on(
        "postgres_changes",
        {
          event: "UPDATE",
          schema: "public",
          table: "ship_interplanetary_travels",
          filter: "id=eq." + tripId,
        },
        (payload) => applyTrip(payload.new as InterplanetaryTravel),
      )
      .subscribe((status) => {
        if (status === "SUBSCRIBED") void reconcileTravel();
      });

    const onVisibilityChange = () => {
      if (document.visibilityState === "visible") void reconcileTravel();
    };
    document.addEventListener("visibilitychange", onVisibilityChange);

    return () => {
      active = false;
      document.removeEventListener("visibilitychange", onVisibilityChange);
      void supabase.removeChannel(channel);
    };
  }, [interplanetaryTravel?.id, interplanetaryTravel?.completed_at, refresh, authRevision]);

  async function handleStartTravel(destinationPlanet: number) {
    setStartingTravel(true);
    setTravelError(null);

    const { data, error: startError } = await supabase.rpc("start_planetary_travel", {
      p_destination_planet: destinationPlanet,
    });

    if (startError) {
      setTravelError(travelErrorMessage(startError));
      setStartingTravel(false);
      return;
    }

    if (data) {
      void syncServerClock();
      setActiveTravel(data);
      refresh();
    } else {
      setTravelError("El servidor no devolvió el registro del viaje.");
    }

    setStartingTravel(false);
  }

  async function handleStartInterplanetaryTravel(coordinate: string) {
    setStartingInterplanetaryTravel(true);
    setTravelError(null);

    const { data, error: startError } = await supabase.rpc("start_interplanetary_travel", {
      p_coordinate: coordinate,
    });

    if (startError) {
      setTravelError(travelErrorMessage(startError.message));
      setStartingInterplanetaryTravel(false);
      return;
    }

    if (data) {
      void syncServerClock();
      setInterplanetaryTravel(data);
      setHangarView("zones");
      setActiveSection("hangar");
      refresh();
    } else {
      setTravelError("El servidor no devolvió el registro del desplazamiento.");
    }

    setStartingInterplanetaryTravel(false);
  }

  async function handleReturnInterplanetaryTravel() {
    setReturningInterplanetaryTravel(true);
    setTravelError(null);

    const playerTow = currentRescueBoard.active_rescue_missions.find(
      (mission) => mission.towing && !mission.returning,
    );
    const npcTow = currentRescueBoard.active_npc_rescue_missions.find(
      (mission) => mission.towing && !mission.returning,
    );
    const rescueTow = playerTow
      ? { missionId: playerTow.id, source: "ship" as const }
      : npcTow
        ? { missionId: npcTow.id, source: "npc" as const }
        : null;

    const { data, error: returnError } = rescueTow
      ? await supabase.rpc("start_rescue_mission_return", {
          p_mission_id: rescueTow.missionId,
          p_source: rescueTow.source,
        })
      : await supabase.rpc("start_interplanetary_return");

    if (returnError) {
      const message = returnError.message ?? "";
      setTravelError(
        message.includes("RESCUE_NOT_READY_TO_RETURN")
          ? "La nave de rescate no está acoplada o el regreso ya comenzó."
          : message.includes("RESCUE_TOW_TRAVEL_NOT_ATTACHED")
            || message.includes("NPC_RESCUE_TOW_TRAVEL_NOT_ATTACHED")
            ? "No se pudo asociar la nave remolcada al viaje de regreso."
            : message.includes("RESCUE_TOW_CAPACITY_OCCUPIED")
              ? "La nave ya está remolcando otra nave."
              : travelErrorMessage(returnError),
      );
      setReturningInterplanetaryTravel(false);
      return;
    }

    if (data) {
      void syncServerClock();
      setInterplanetaryTravel(data);
      setHangarView("zones");
      refresh();
    } else {
      setTravelError("El servidor no devolvió el registro del regreso.");
    }

    setReturningInterplanetaryTravel(false);
  }

  async function handleStopTravel() {
    setStoppingTravel(true);
    setTravelError(null);

    const { data, error: stopError } = await supabase.rpc("stop_planetary_travel");
    if (stopError) {
      setTravelError(travelErrorMessage(stopError));
      void refresh();
      setStoppingTravel(false);
      return;
    }

    if (!data) {
      setTravelError("El servidor no confirmó la detención del viaje.");
      void refresh();
      setStoppingTravel(false);
      return;
    }

    const stoppedTrip = data as PlanetaryTravel;
    setActiveTravel(
      stoppedTrip.status === "out_of_fuel" && stoppedTrip.completed_at === null
        ? stoppedTrip
        : null,
    );
    setHangarView("planetary");
    if (stoppedTrip.status === "arrived") {
      setTravelError("La nave alcanzó el destino antes de completar la detención.");
    } else if (stoppedTrip.status === "out_of_fuel") {
      setTravelError("La nave agotó el combustible y quedó detenida en el espacio.");
    } else if (stoppedTrip.status !== "stopped") {
      setTravelError("El servidor no confirmó la detención del viaje.");
    }
    void syncServerClock();
    void refresh();
    setStoppingTravel(false);
  }

  async function handleCarrierDisembark() {
    if (!currentCarrierReservation || currentCarrierReservation.status !== "boarded" || carrierDisembarkBusy) return;

    setCarrierDisembarkBusy(true);
    setCarrierDisembarkError(null);

    const { error: disembarkError } = await supabase.rpc("disembark_interstellar_carrier", {
      p_reservation_id: currentCarrierReservation.id,
    });

    if (disembarkError) {
      setCarrierDisembarkError(carrierDisembarkErrorMessage(disembarkError));
      setCarrierDisembarkBusy(false);
      return;
    }

    setCarrierReservation(null);
    setCarrierDisembarkError(null);
    setCarrierDisembarkBusy(false);
    refresh();
  }

  async function handleSignOut() {
    const { error: signOutError } = await supabase.auth.signOut({ scope: "local" });
    if (!signOutError) navigate(withWindowContext("/login"), { replace: true });
  }

  if (loading) {
    return <main className="port-state"><ModuleLoadingState message="Localizando nave…" /></main>;
  }

  if (error) {
    return (
      <main className="port-state">
        <div className="port-state__message">
          <p className="port-eyebrow">Error de localización</p>
          <h1>No se pudo localizar tu nave.</h1>
          <p role="alert">{error}</p>
          <button type="button" onClick={() => window.location.reload()}>Reintentar</button>
        </div>
      </main>
    );
  }

  if (!ship) {
    return <main className="port-state"><p>Abriendo puerto…</p></main>;
  }

  if (!system) {
    return (
      <main className="port-state">
        <p role="alert">No se pudo resolver el sistema de la ubicación actual.</p>
      </main>
    );
  }

  if (!serverClockReady) {
    return <main className="port-state"><ModuleLoadingState message="Sincronizando reloj del servidor…" /></main>;
  }

  const coordinate = [
    formatAxisCoordinate(system.x),
    formatAxisCoordinate(system.y),
    formatAxisCoordinate(system.z),
  ].join(", ");
  const isInPlanetarySpace = ship.space_x !== null && ship.space_y !== null;
  const hasPersistedSpacePosition = isInPlanetarySpace || Boolean(
    ship.local_zone_trip_id || ship.local_zone_planetary_trip_id || (ship.local_zone_side && ship.local_zone_coordinate),
  );
  const isOutOfFuel = Number(ship.fuel) <= 0;
  const rescuedShipPosition = isOutOfFuel
    && hasPersistedSpacePosition
    && currentRescueBoard.stranded_ship_position
    && Number.isFinite(Date.parse(currentRescueBoard.stranded_ship_position.deadline_at))
    && Date.parse(currentRescueBoard.stranded_ship_position.deadline_at) > now
    ? currentRescueBoard.stranded_ship_position
    : null;
  const latestInterplanetaryDriftDeadline = interplanetaryDriftStartedAt
    ? Date.parse(interplanetaryDriftStartedAt) + 3 * 60 * 60 * 1000
    : Number.NaN;
  const hasRecentInterplanetaryDrift = Boolean(
    isOutOfFuel
    && hasPersistedSpacePosition
    && (
      rescuedShipPosition
      || (
        interplanetaryDriftCoordinate
        && Number.isFinite(latestInterplanetaryDriftDeadline)
        && now < latestInterplanetaryDriftDeadline
      )
    ),
  );
  const isInInterplanetaryZone = Boolean(
    ship.local_zone_coordinate || hasRecentInterplanetaryDrift,
  );
  const isDockedAtPlanet = !hangarLoading
    && carrierReservationReadyForCurrentShip
    && !["boarded", "in_transit"].includes(currentCarrierReservation?.status ?? "")
    && !activeTravel
    && interplanetaryTravel?.completed_at !== null
    && !isInInterplanetaryZone
    && ship.space_x === null
    && ship.space_y === null
    && ship.local_zone_trip_id === null
      && ship.local_zone_planetary_trip_id === null
    && ship.local_zone_side === null
    && ship.local_zone_coordinate === null;
  const isAtJumpPort = isDockedAtPlanet && ship.planet_number === system.jump_port_planet;

  const referencePlanetNumber = rescuedShipPosition?.reference_planet_number ?? ship.planet_number;
  const currentPlanetName = planets.find((planet) => planet.planet_number === referencePlanetNumber)?.name
    ?? "Nombre desconocido";
  const canOperateProbesAtCurrentCoordinate = Boolean(
    !hangarLoading
    && ship.local_zone_coordinate
    && ship.local_zone_side
    && (ship.local_zone_trip_id || ship.local_zone_planetary_trip_id)
    && !activeTravel
    && interplanetaryTravel?.completed_at !== null
    && ship.space_x === null
    && ship.space_y === null
    && !["boarded", "in_transit"].includes(currentCarrierReservation?.status ?? "")
  );
  const currentProbeLocation = canOperateProbesAtCurrentCoordinate
    ? {
        system_x: ship.x,
        system_y: ship.y,
        system_z: ship.z,
        planet_number: ship.planet_number,
        planet_name: currentPlanetName,
        coordinate: ship.local_zone_coordinate as string,
      }
    : null;
  const deployedProbeCoordinates = Array.from(new Set(
    deployedProbeStatuses
      .filter((probe) => (
        probe.deployed_system_x === ship.x
        && probe.deployed_system_y === ship.y
        && probe.deployed_system_z === ship.z
        && probe.deployed_planet_number === ship.planet_number
      ))
      .map((probe) => probe.deployed_coordinate),
  ));

  const strandedInterplanetaryCoordinate = isOutOfFuel && isInInterplanetaryZone
    ? rescuedShipPosition?.coordinate ?? interplanetaryDriftCoordinate ?? ship.local_zone_coordinate
    : null;
  const strandedInterplanetarySide = isOutOfFuel && isInInterplanetaryZone
    ? rescuedShipPosition?.side ?? interplanetaryDriftSide ?? ship.local_zone_side
    : ship.local_zone_side;
  const displayedInterplanetaryCoordinate = strandedInterplanetaryCoordinate
    ?? ship.local_zone_coordinate;
  const currentLocationLabel = isInInterplanetaryZone
    ? isOutOfFuel
      ? `Varada en ${displayedInterplanetaryCoordinate}`
      : `Coordenada ${displayedInterplanetaryCoordinate}`
    : isInPlanetarySpace ? "Espacio orbital" : currentPlanetName;
  const currentLocationDescription = isInInterplanetaryZone
    ? `Espacio interplanetario · ${strandedInterplanetarySide === "inner" ? "lado interior" : "lado exterior"}`
    : isInPlanetarySpace
      ? isOutOfFuel ? "Espacio orbital · a la deriva" : "Espacio orbital"
      : isAtJumpPort ? "Puerto de salto" : "Ubicación planetaria";
  const activeFuelTrip = activeTravel
    ?? (interplanetaryTravel?.completed_at === null ? interplanetaryTravel : null);
  const progressDepartureMs = activeFuelTrip ? Date.parse(activeFuelTrip.departed_at) : 0;
  const progressArrivalMs = activeFuelTrip ? Date.parse(activeFuelTrip.arrives_at) : 0;
  const progressPausedMs = activeFuelTrip
    ? Math.max(0, Number(activeFuelTrip.fuel_paused_seconds ?? 0) * 1000)
    : 0;
  const progressMovementDurationMs = Math.max(
    0,
    progressArrivalMs - progressDepartureMs - progressPausedMs,
  );
  const progressEffectiveNowMs = activeFuelTrip?.status === "out_of_fuel"
    ? Date.parse(activeFuelTrip.fuel_accounted_until)
    : now;
  const progressMovementElapsedMs = progressEffectiveNowMs - progressDepartureMs - progressPausedMs;
  const travelProgress = activeFuelTrip && progressMovementDurationMs > 0
    ? Math.max(0, Math.min(1, progressMovementElapsedMs / progressMovementDurationMs))
    : null;
  const fuelTripDurationSeconds = activeFuelTrip
    ? Math.max(
        0,
        (Date.parse(activeFuelTrip.arrives_at) - Date.parse(activeFuelTrip.departed_at)) / 1000
          - Number(activeFuelTrip.fuel_paused_seconds ?? 0),
      )
    : 0;
  const fuelAccountedAtMs = activeFuelTrip
    ? Date.parse(activeFuelTrip.fuel_accounted_until)
    : 0;
  const fuelEffectiveAtMs = activeFuelTrip
    ? activeFuelTrip.status === "out_of_fuel"
      ? fuelAccountedAtMs
      : Math.min(now, Date.parse(activeFuelTrip.arrives_at))
    : 0;
  const fuelElapsedSeconds = activeFuelTrip
    ? Math.max(0, (fuelEffectiveAtMs - fuelAccountedAtMs) / 1000)
    : 0;
  const remainingTripFuel = activeFuelTrip
    ? Math.max(0, Number(activeFuelTrip.fuel_cost) - Number(activeFuelTrip.fuel_consumed))
    : 0;
  const fuelRatePerSecond = activeFuelTrip && fuelTripDurationSeconds > 0
    ? Number(activeFuelTrip.fuel_cost) / fuelTripDurationSeconds
    : 0;
  const interpolatedFuelConsumption = activeFuelTrip
    ? Math.min(Number(ship.fuel), remainingTripFuel, fuelElapsedSeconds * fuelRatePerSecond)
    : 0;
  const consumablesEffectiveAtMs = activeFuelTrip
    ? activeFuelTrip.status === "out_of_fuel"
      ? now
      : Math.min(
          now,
          Date.parse(activeFuelTrip.completed_at ?? activeFuelTrip.arrives_at),
          Date.parse(activeFuelTrip.arrives_at),
        )
    : 0;
  const foodAccountedAtMs = activeFuelTrip
    ? Date.parse(activeFuelTrip.food_accounted_until)
    : 0;
  const waterAccountedAtMs = activeFuelTrip
    ? Date.parse(activeFuelTrip.water_accounted_until)
    : 0;
  const foodElapsedSeconds = activeFuelTrip
    ? Math.max(0, (consumablesEffectiveAtMs - foodAccountedAtMs) / 1000)
    : 0;
  const waterElapsedSeconds = activeFuelTrip
    ? Math.max(0, (consumablesEffectiveAtMs - waterAccountedAtMs) / 1000)
    : 0;
  const foodRatePerSecond = activeFuelTrip
    ? 2 * Number(activeFuelTrip.food_crew_count) * Number(activeFuelTrip.food_consumption_multiplier) / 60
    : 0;
  const waterRatePerSecond = activeFuelTrip
    ? 2 * Number(activeFuelTrip.food_crew_count) * Number(activeFuelTrip.water_consumption_multiplier) / 60
    : 0;
  const foodConsumptionRemainder = activeFuelTrip
    ? Number(activeFuelTrip.food_consumption_remainder ?? 0)
    : 0;
  const interpolatedFoodConsumption = activeFuelTrip
    ? Math.min(
        Math.floor(Math.max(0, Number(ship.food))),
        Math.floor(foodElapsedSeconds * foodRatePerSecond + foodConsumptionRemainder),
      )
    : 0;
  const interpolatedWaterConsumption = activeFuelTrip
    ? Math.min(Number(ship.water), waterElapsedSeconds * waterRatePerSecond)
    : 0;
  const displayShip = activeFuelTrip
    ? {
        ...ship,
        fuel: Math.max(0, Number(ship.fuel) - interpolatedFuelConsumption),
        food: Math.max(0, Math.floor(Number(ship.food)) - interpolatedFoodConsumption),
        water: Math.max(0, Number(ship.water) - interpolatedWaterConsumption),
      }
    : ship;
  const displayActiveTravel = activeTravel
    ? {
        ...activeTravel,
        fuel_consumed: Number(activeTravel.fuel_consumed) + interpolatedFuelConsumption,
        food_consumed: Math.floor(Number(activeTravel.food_consumed) + interpolatedFoodConsumption),
        water_consumed: Number(activeTravel.water_consumed) + interpolatedWaterConsumption,
      }
    : null;
  const displayInterplanetaryTravel = interplanetaryTravel?.completed_at === null
    ? {
        ...interplanetaryTravel,
        fuel_consumed: Number(interplanetaryTravel.fuel_consumed) + interpolatedFuelConsumption,
        food_consumed: Math.floor(Number(interplanetaryTravel.food_consumed) + interpolatedFoodConsumption),
        water_consumed: Number(interplanetaryTravel.water_consumed) + interpolatedWaterConsumption,
      }
    : interplanetaryTravel
      ? { ...interplanetaryTravel, food_consumed: Math.floor(Number(interplanetaryTravel.food_consumed)) }
      : null;
  const driftStartedAt = Number(ship.fuel) <= 0
    ? rescuedShipPosition?.stranded_at
      ?? (isInInterplanetaryZone
        ? interplanetaryDriftStartedAt
          ?? (interplanetaryTravel?.status === "out_of_fuel"
            ? interplanetaryTravel.completed_at ?? interplanetaryTravel.fuel_accounted_until
            : null)
        : isInPlanetarySpace
          ? planetaryDriftStartedAt
            ?? (activeTravel?.status === "out_of_fuel" ? activeTravel.fuel_accounted_until : null)
          : null)
    : null;
  const showInterstellarJumpScreen = currentCarrierReservation?.status === "in_transit";
  const captainName = typeof user?.user_metadata?.username === "string" && user.user_metadata.username.trim()
    ? user.user_metadata.username.trim()
    : user?.email?.split("@")[0] ?? "Comandante";
  const captainAvatar = typeof user?.user_metadata?.avatar_url === "string"
    ? user.user_metadata.avatar_url
    : null;
  const shipClassLabel = ship.class === "cangrejo" ? "Cangrejo espacial" : ship.class;

  return (
    <main className="port-layout">
      <header className="port-head">
        <button
          type="button"
          className="port-head__identity"
          aria-label={`Editar perfil de Cptn. ${captainName}`}
          title="Editar perfil"
          onClick={() => setProfileDialogOpen(true)}
        >
          <span className="port-head__avatar" aria-hidden="true">
            {captainAvatar ? <img src={captainAvatar} alt="" /> : <UserRound size={16} strokeWidth={1.6} />}
          </span>
          <span className="port-head__captain" title={`Cptn. ${captainName}`}>Cptn. {captainName}</span>
        </button>
        <div className="port-head__resources" aria-label="Estado de recursos">
          <ResourceIndicator icon={Fuel} label="Combustible" current={displayShip.fuel} maximum={displayShip.max_fuel} detail={formatFuelQuantity(displayShip.fuel) + " / " + formatFuelQuantity(displayShip.max_fuel)} blinkBelowThreshold />
          <ResourceIndicator icon={Utensils} label="Alimento" current={displayShip.food} maximum={displayShip.max_food} blinkBelowThreshold />
          <ResourceIndicator icon={Droplets} label="Agua" current={displayShip.water} maximum={displayShip.max_water} blinkBelowThreshold />
          <ResourceIndicator icon={Shield} label="Integridad del casco" current={displayShip.hull_integrity} maximum={displayShip.max_hull} />
        </div>
        {travelProgress !== null ? (
          <div
            className="port-head__travel-progress"
            role="progressbar"
            aria-label="Progreso del viaje"
            aria-valuemin={0}
            aria-valuemax={100}
            aria-valuenow={Math.round(travelProgress * 100)}
            aria-valuetext={`${Math.round(travelProgress * 100)} % completado`}
          >
            <span
              className="port-head__travel-comet"
              style={{ width: `${travelProgress * 100}%` }}
            />
          </div>
        ) : null}
      </header>

      <div className="port-notifications">
        <ProbeReadyAlerts
          shipId={ship.id}
          notificationPreferences={notificationPreferences.probes}
          onProbeStatusChange={handleProbeStatusChange}
        />
        <RescueMissionAlerts
          missions={unseenRescueMissions}
          foundMissions={foundRescueNotifications}
          now={now}
          onOpenMissions={() => setActiveSection("missions")}
          onOpenFound={handleOpenFoundRescue}
        />
      </div>


      <div className="port-workspace">
        <aside className="port-sidebar" aria-label="Secciones del juego">
          <nav className="port-sidebar__navigation" aria-label="Navegación principal">
            {navigationGroups.map((group) => (
              <div className="port-sidebar__group" key={group.label} role="group" aria-label={group.label}>
                {group.items.map((item) => {
                  if (
                    (item.id === "crew" && !isAtJumpPort && !hasOwnedCrew)
                    || (item.id === "market" && !isDockedAtPlanet)
                    || (item.id === "workshop" && !isDockedAtPlanet && !hasFabricationModule)
                    || (item.id === "research" && !hasResearchModule)
                  ) return null;
                  const visibleItemLabel = item.id === "crew" && isAtJumpPort
                    ? "Agencia de contratación"
                    : item.label;
                  const rescueAlert = item.id === "missions" && hasUnseenRescueMissions;
                  const probeReadyAlert = item.id === "ship" && notificationReadyProbeStatuses.length > 0;
                  const carrierAlert = item.id === "carrier" && unreadCarrierPortSignals.length > 0;
                  const carrierLastCall = unreadCarrierPortSignals.some((signal) => signal.phase === "last_call");
                  const carrierAlertLabel = unreadCarrierPortSignals
                    .map((signal) => (
                      (signal.phase === "last_call" ? "Última llamada" : "Porta-naves en puerto")
                      + " · " + signal.origin_port_planet_name
                    ))
                    .join(" / ");
                  const sidebarTitle = probeReadyAlert
                    ? `${group.label} · ${visibleItemLabel} · ${notificationReadyProbeStatuses.length} sonda(s) lista(s) para recoger`
                    : carrierAlert
                      ? `${group.label} · ${visibleItemLabel} · ${carrierAlertLabel}`
                      : `${group.label} · ${visibleItemLabel}`;
                  const Icon = rescueAlert
                    ? Siren
                    : probeReadyAlert
                      ? Satellite
                      : carrierAlert
                        ? carrierLastCall ? PlaneTakeoff : PlaneLanding
                        : item.icon;
                  const selected = activeSection === item.id;

                  return (
                    <button
                      key={item.id}
                      type="button"
                      className={`port-sidebar__button${selected ? " is-active" : ""}${rescueAlert ? " is-rescue-alert" : ""}${probeReadyAlert ? " is-probe-ready-alert" : ""}${carrierAlert ? " is-carrier-alert" + (carrierLastCall ? " is-carrier-alert--last-call" : "") : ""}`}
                      aria-label={rescueAlert
                        ? "Misiones: nueva señal de rescate"
                        : probeReadyAlert
                          ? "Registro de la nave: sonda lista para ser recogida"
                          : carrierAlert ? "Porta-naves: " + carrierAlertLabel : visibleItemLabel}
                      aria-pressed={selected}
                      title={sidebarTitle}
                      onClick={() => setActiveSection(item.id)}
                    >
                      <Icon size={19} strokeWidth={1.7} />
                    </button>
                  );
                })}
              </div>
            ))}
          </nav>

          <div className="port-sidebar__footer">
            <div className="port-sidebar__settings-wrap">
              <button
                type="button"
                className={"port-sidebar__button" + (settingsOpen ? " is-active" : "")}
                aria-label="Ajustes"
                aria-controls="settings-dialog"
                aria-expanded={settingsOpen}
                title="Ajustes"
                onClick={() => setSettingsOpen((current) => !current)}
              >
                <Settings size={18} strokeWidth={1.7} />
              </button>
            </div>
            <button
              type="button"
              className="port-sidebar__button"
              aria-label="Cerrar sesión"
              title={user?.email ? `Cerrar sesión: ${user.email}` : "Cerrar sesión"}
              onClick={handleSignOut}
            >
              <LogOut size={18} strokeWidth={1.7} />
            </button>
          </div>
        </aside>

        <section className={`port-main${activeSection === "market" ? " port-main--market" : activeSection === "workshop" ? " port-main--workshop" : activeSection === "bank" ? " port-main--finance" : activeSection === "missions" ? " port-main--missions" : activeSection === "crew" ? " port-main--crew" : activeSection === "research" ? " port-main--research" : ""}`} aria-live="polite">
          {currentCarrierReservation?.status === "boarded" ? (
            <CarrierBoardingNotice
              reservation={currentCarrierReservation}
              now={now}
              busy={carrierDisembarkBusy}
              error={carrierDisembarkError}
              onDisembark={() => { void handleCarrierDisembark(); }}
            />
          ) : null}
          <div className={`port-main__content${showInterstellarJumpScreen ? " is-interstellar-jump" : ""}`}>
            <div className="port-main__section-content" aria-hidden={showInterstellarJumpScreen}>
          {!activeSection ? (
            <div className="port-overview">
              <p className="port-eyebrow">Puerto / Ubicación actual</p>
              <h1>{system.name}</h1>
              <p className="port-coordinate">[{coordinate}]</p>
              <div className="port-location-card">
                <MapPin size={17} />
                <div>
                  <strong>{currentLocationLabel}</strong>
                  <span>{currentLocationDescription}</span>
                </div>
              </div>
            </div>
          ) : null}

          {activeSection === "carrier" ? (
            <TravelAgency
              ship={ship}
              system={system}
              now={now}
              planetName={currentPlanetName}
              isAtJumpPort={isAtJumpPort}
              isDockedAtPlanet={isDockedAtPlanet}
              startingPortTravel={startingTravel}
              onTravelToPort={() => { void handleStartTravel(system.jump_port_planet); }}
              onShipUpdated={refresh}
              activeReservation={currentCarrierReservation}
              onReservationChange={setCarrierReservation}
              portSignals={carrierNoticeSignals}
              onDismissPortSignals={dismissCarrierPortSignals}
            />
          ) : null}

          {activeSection === "hangar" ? (
            <div className="port-hangar-view">
              {hangarLoading ? (
                <ModuleLoadingState message="Resolviendo ubicación y estado del tránsito…" />
              ) : (
                <HangarPanel
                  view={hangarView}
                  ship={displayShip}
                  system={system}
                  planets={planets}
                  travelConfig={travelConfig}
                  activeCrewCount={activeCrewCount}
                  activeTravel={displayActiveTravel}
                  interplanetaryTravel={displayInterplanetaryTravel}
                  now={now}
                  driftStartedAt={driftStartedAt}
                  recoveryWindow={Boolean(
                    (activeTravel?.status === "out_of_fuel" && activeTravel.completed_at === null)
                    || (interplanetaryTravel?.status === "out_of_fuel" && interplanetaryTravel.completed_at === null)
                  )}
                  driftCoordinate={strandedInterplanetaryCoordinate}
                  driftReferencePlanetNumber={rescuedShipPosition?.reference_planet_number ?? null}
                  systemCoordinate={coordinate}
                  deployedProbeCoordinates={deployedProbeCoordinates}
                  rescueCoordinates={currentRescueBoard.rescue_targets
                    .filter((target) => target.reference_planet_number === ship.planet_number)
                    .map((target) => target.coordinate)}
                   onToggleView={() => {
                     if (
                       activeTravel
                       || interplanetaryTravel?.completed_at === null
                       || ship.local_zone_coordinate
                       || strandedInterplanetaryCoordinate
                     ) return;
                     setHangarView((currentView) => currentView === "planetary" ? "zones" : "planetary");
                   }}
                  starting={startingTravel}
                  stopping={stoppingTravel}
                  travelError={travelError}
                  onStartTravel={(destinationPlanet) => { void handleStartTravel(destinationPlanet); }}
                  onStopTravel={() => { void handleStopTravel(); }}
                  startingInterplanetaryTravel={startingInterplanetaryTravel}
                  returningInterplanetaryTravel={returningInterplanetaryTravel}
                  onStartInterplanetaryTravel={(coordinate) => { void handleStartInterplanetaryTravel(coordinate); }}
                  onReturnInterplanetaryTravel={() => { void handleReturnInterplanetaryTravel(); }}
                />
              )}
            </div>
          ) : null}

          {activeSection === "market" ? (
            <MarketPanel
              canTrade={
                isDockedAtPlanet
                && !["boarded", "in_transit"].includes(currentCarrierReservation?.status ?? "")
              }
              planetName={currentPlanetName}
              systemCoordinate={coordinate}
              onTransactionComplete={refresh}
            />
          ) : null}

          {activeSection === "bank" ? (
            <BankPanel
              onBankChanged={refresh}
              now={now}
              planetName={currentPlanetName}
              systemCoordinate={coordinate}
            />
          ) : null}

          {activeSection === "workshop" ? (
            <WorkshopPanel
              canTrade={
                isDockedAtPlanet
                && !["boarded", "in_transit"].includes(currentCarrierReservation?.status ?? "")
              }
              planetName={currentPlanetName}
              systemCoordinate={coordinate}
              onTransactionComplete={refresh}
              hasFabricationModule={hasFabricationModule}
              isDockedAtPlanet={isDockedAtPlanet}
            />
          ) : null}

          {activeSection === "crew" ? (
            <CrewPanel
              system={system ? { x: system.x, y: system.y, z: system.z } : null}
              canRecruit={
                isAtJumpPort
                && !["boarded", "in_transit"].includes(currentCarrierReservation?.status ?? "")
              }
              isAtJumpPort={isAtJumpPort}
              hasCrew={hasOwnedCrew}
              planetName={currentPlanetName}
              systemCoordinate={coordinate}
              now={now}
              serverClockReady={serverClockReady}
              onCrewAvailabilityChange={setHasOwnedCrew}
              onTransactionComplete={handleCrewTransactionComplete}
            />
          ) : null}

          {activeSection === "missions" ? (
            <MissionsPanel
              onMissionChanged={refresh}
              now={now}
              planetName={currentPlanetName}
              systemCoordinate={coordinate}
              rescueBoard={currentRescueBoard}
              onRescueBoardChanged={handleRescueBoardChanged}
            />
          ) : null}

          {activeSection === "research" ? (
            <ResearchPanel now={now} />
          ) : null}

          <div className="port-ship-profile" hidden={activeSection !== "ship"}>
            <header className="port-ship-profile__heading">
              <div className="port-ship-profile__title">
                <Rocket size={24} strokeWidth={1.65} aria-hidden="true" />
                <h1>{ship.name}</h1>
              </div>
              <p className="port-ship-profile__class">{shipClassLabel}</p>
            </header>
            <div className={"port-ship-profile__body" + (shipProfileView === "warehouse" ? " is-warehouse" : "") + (shipProfileView === "probes" ? " is-probes" : "")}>
            {shipProfileView === "profile" ? (
            <div className="port-ship-profile__columns">
              <div className="port-ship-profile__resources">
                <ShipResourceGrid ship={displayShip} occupiedVolumeM3={shipIntegrityModules.reduce((sum, module) => sum + (module.physical_volume_m3 ?? 0), 0)} />
              </div>
              <div className="port-ship-profile__modules">
                <ShipIntegrityPanel
                  modules={shipIntegrityModules}
                  mdasModules={shipMdasModules}
                  storage={shipStorageDetails}
                  crew={shipCrewRoster}
                  removableModuleIds={removableShipModuleIds}
                  onRemoveModule={handleShipModuleRemoval}
                  canManageModules={isDockedAtPlanet}
                  onInstallModuleUpgrade={handleShipModuleUpgrade}
                  foodControls={shipFoodControls}
                  canRefillFuel={shipRefillAvailability.fuel}
                  canRefillWater={shipRefillAvailability.water}
                  onRefill={handleShipRefill}
                />
              </div>
            </div>
            ) : null}
            {activeSection === "ship" ? (
              <div className={"port-ship-profile__loadout" + (shipProfileView !== "profile" ? " is-hidden" : "")}>
              <ShipLoadoutPanel
                shipId={ship.id}
                canUnpack={isDockedAtPlanet || Boolean(activeFuelTrip)}
                canRefillFuel={!["boarded", "in_transit"].includes(currentCarrierReservation?.status ?? "")}
                displayFuel={displayShip.fuel}
                canManageModules={isDockedAtPlanet}
                isInFlight={Boolean(activeFuelTrip)}
                onShipUpdated={handleShipLoadoutUpdated}
                onModulesChange={handleShipModulesChange}
                onStorageDetailsChange={handleShipStorageDetailsChange}
                onMdasModulesChange={setShipMdasModules}
                onRegisterRefillHandler={registerShipRefillHandler}
                onRegisterRefillAvailability={registerShipRefillAvailability}
                onFoodControlsChange={setShipFoodControls}
                onRegisterModuleRemoval={registerModuleRemoval}
                onRegisterModuleUpgradeHandler={registerModuleUpgradeHandler}
                onWarehouseInventoryChange={handleWarehouseInventoryChange}
              />
              </div>
            ) : null}
            {shipProfileView === "probes" ? (
              <ProbeManagementPanel
                shipId={ship.id}
                currentLocation={currentProbeLocation}
                activeRescueMissions={[
                  ...currentRescueBoard.active_rescue_missions.map((mission) => ({
                    ...mission,
                    mission_type: "ship_rescue" as const,
                    can_scan: Boolean(mission.can_scan),
                    can_dock: Boolean(mission.can_dock),
                    towing: Boolean(mission.towing),
                    returning: Boolean(mission.returning),
                  })),
                  ...currentRescueBoard.active_npc_rescue_missions.map((mission) => ({
                    ...mission,
                    mission_type: "npc_rescue" as const,
                  })),
                ]}
                travelContext={{
                  originPlanetNumber: ship.planet_number,
                  planets,
                  system,
                  travelConfig,
                  activeCrewCount,
                  now,
                  canStart: Boolean(
                    isDockedAtPlanet
                    && Number(ship.fuel) > 0
                    && !startingTravel
                    && !startingInterplanetaryTravel
                    && !returningInterplanetaryTravel
                  ),
                }}
                onStartRescueTravel={(coordinate) => { void handleStartInterplanetaryTravel(coordinate); }}
                onRescueDiscovered={handleRescueDiscovered}
                onShipUpdated={handleShipLoadoutUpdated}
              />
            ) : null}
            {shipProfileView === "warehouse" ? (
              <WarehousePanel inventory={shipWarehouseInventory} tanks={shipStorageDetails.liquid_tanks} />
            ) : null}
            </div>
            <footer className={"port-ship-profile__views crew-research__branches" + (shipProfileView === "probes" ? " is-probes" : "")} aria-label="Vistas de la nave">
              <button type="button" className={shipProfileView === "profile" ? "is-selected" : ""} aria-current={shipProfileView === "profile" ? "page" : undefined} aria-label="Perfil de nave" title="Perfil de nave" onClick={() => setShipProfileView("profile")}>
                <Rocket size={17} strokeWidth={1.8} aria-hidden="true" />
              </button>
              {shipIntegrityModules.some((module) => module.family === "mdas") ? (
                  <button type="button" className={shipProfileView === "probes" ? "is-selected" : ""}
                    aria-current={shipProfileView === "probes" ? "page" : undefined}
                    aria-label="Gestión de sondas" title="Gestión de sondas"
                    onClick={() => setShipProfileView("probes")}>
                    <Satellite size={17} strokeWidth={1.8} aria-hidden="true" />
                  </button>
                ) : null}
              <button type="button" className={shipProfileView === "warehouse" ? "is-selected" : ""} aria-current={shipProfileView === "warehouse" ? "page" : undefined} aria-label="Almacenes" title="Almacenes" onClick={() => setShipProfileView("warehouse")}>
                <ShelvingUnit size={17} strokeWidth={1.8} aria-hidden="true" />
              </button>
            </footer>
          </div>
            </div>
            {showInterstellarJumpScreen ? (
              <InterstellarJumpScreen
                reservation={currentCarrierReservation!}
                now={now}
              />
            ) : null}
          </div>
        </section>
      </div>


      <SettingsDialog
        open={settingsOpen}
        theme={appearanceTheme}
        preferences={notificationPreferences}
        onThemeChange={setAppearanceTheme}
        onPreferencesChange={setNotificationPreferences}
        onClose={() => setSettingsOpen(false)}
      />

      {user ? (
        <EditProfileDialog
          user={user}
          open={profileDialogOpen}
          onClose={() => setProfileDialogOpen(false)}
        />
      ) : null}
    </main>
  );
}
