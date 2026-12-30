import { useCallback, useEffect, useMemo, useState } from "react";
import {
  Check,
  Radar,
  Circle,
  Clock,
  Droplets,
  Earth,
  Fuel,
  Galaxy,
  LandPlot,
  LoaderCircle,
  PackageOpen,
  Plus,
  RotateCcw,
  Satellite,
  SatelliteDish,
  SquareChevronsDown,
  Utensils,
  Trash2,
  X,
} from "lucide-react";
import { supabase } from "../../lib/supabase";
import { backendErrorMessage } from "../../lib/backendErrors";
import { formatDisplayNumber } from "../../lib/numberFormat";
import { formatFuelQuantity } from "../../lib/shipResources";
import {
  estimateInterplanetaryTravel,
  formatInterplanetaryTravelDuration,
} from "../../lib/interplanetaryTravelEstimate";
import type { Planet, System, Tables } from "../../types/database";
import type {
  MdasModule,
  ProbeInstanceSummary,
  ProbeInventoryItem,
  ShipModule,
} from "./ShipLoadoutPanel";

type ProbeLoadout = {
  modules: ShipModule[];
  mdas_modules: MdasModule[];
  probe_inventory: ProbeInventoryItem[];
  stored_probe_instances: ProbeInstanceSummary[];
  cargo: { capacity_m3: number; used_m3: number; free_m3: number };
  liquid_tanks: Array<{ capacity_l: number; quantity_l: number; free_l: number; good_code: string | null }>;
  fuel: { current: number; maximum: number };
  water: { current: number; maximum: number };
};

type ProbeLocation = {
  system_x: number;
  system_y: number;
  system_z: number;
  planet_number: number;
  planet_name: string;
  coordinate: string;
} | null;

type ActiveRescueMission = {
  id: string;
  mission_type: "ship_rescue" | "npc_rescue";
  ship_name: string;
  reference_planet_number: number;
  reference_planet_name: string;
  coordinate: string | null;
  next_scan_at?: string | null;
  can_scan: boolean;
  can_dock: boolean;
  towing: boolean;
  returning: boolean;
};

type RescueTravelContext = {
  originPlanetNumber: number;
  planets: Planet[];
  system: System | null;
  travelConfig: Tables<"planetary_travel_config"> | null;
  activeCrewCount: number | null;
  now: number;
  canStart: boolean;
};

type Props = {
  shipId: string;
  currentLocation: ProbeLocation;
  activeRescueMissions: ActiveRescueMission[];
  travelContext: RescueTravelContext;
  onStartRescueTravel: (coordinate: string) => void;
  onRescueDiscovered: (mission: ActiveRescueMission & { coordinate: string }) => void;
  onShipUpdated: () => void;
};

type Operation = "deploy" | "retrieve" | "unload" | "restore";

function isRecoverableHere(probe: ProbeInstanceSummary, location: ProbeLocation): boolean {
  return Boolean(
    location
    && location.system_x === probe.deployed_system_x
    && location.system_y === probe.deployed_system_y
    && location.system_z === probe.deployed_system_z
    && location.planet_number === probe.deployed_planet_number
    && location.coordinate === probe.deployed_coordinate,
  );
}

function formatProbeType(value: string): string {
  const labels: Record<string, string> = {
    analysis: "Análisis",
    rescue: "Exploración y rescate",
  };
  return labels[value] ?? value.replaceAll("_", " ");
}

function formatAxisCoordinate(value: number | null): string {
  if (value === null) return "—";
  if (value === 0) return "A";
  return `${value < 0 ? "-" : ""}${String.fromCharCode(65 + Math.abs(value))}`;
}

export function ProbeManagementPanel({
  shipId,
  currentLocation,
  activeRescueMissions,
  travelContext,
  onStartRescueTravel,
  onRescueDiscovered,
  onShipUpdated,
}: Props) {
  const [loadout, setLoadout] = useState<ProbeLoadout | null>(null);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState<string | null>(null);
  const [selectedMdasId, setSelectedMdasId] = useState<string | null>(null);
  const [selectedProbeId, setSelectedProbeId] = useState<string | null>(null);
  const [cyclePickerProbeId, setCyclePickerProbeId] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  const refresh = useCallback(async () => {
    const { data, error: requestError } = await supabase.rpc("get_ship_loadout");
    if (requestError) {
      setError(backendErrorMessage(requestError, "No se pudo consultar el MDAS."));
      return;
    }
    const next = data as unknown as ProbeLoadout;
    setLoadout(next);
    setSelectedMdasId((current) => (
      current && next.mdas_modules.some((module) => module.id === current)
        ? current
        : next.mdas_modules[0]?.id ?? null
    ));
    const probes = next.mdas_modules.flatMap((module) => module.slots.map((slot) => slot.instance));
    setSelectedProbeId((current) => (
      current && probes.some((probe) => probe.id === current)
        ? current
        : probes[0]?.id ?? null
    ));
    setError(null);
  }, []);

  useEffect(() => {
    let active = true;
    const load = async () => {
      setLoading(true);
      await refresh();
      if (active) setLoading(false);
    };
    void load();
    return () => { active = false; };
  }, [refresh, shipId]);

  const mdas = useMemo(
    () => loadout?.mdas_modules.find((module) => module.id === selectedMdasId) ?? loadout?.mdas_modules[0] ?? null,
    [loadout, selectedMdasId],
  );
  const slots = useMemo(() => {
    if (!mdas) return [];
    const occupied = new Map(mdas.slots.map((slot) => [slot.slot_number, slot]));
    return Array.from({ length: Math.min(5, mdas.probe_capacity) }, (_, index) => ({
      slotNumber: index + 1,
      slot: occupied.get(index + 1) ?? null,
    }));
  }, [mdas]);
  const selectedProbe = mdas?.slots.find((slot) => slot.instance.id === selectedProbeId)?.instance ?? null;
  const deployed = selectedProbe?.status === "deployed";
  const hasActiveRescueTow = activeRescueMissions.some((mission) => mission.towing);
  const pendingRescueDockMission = hasActiveRescueTow
    ? null
    : activeRescueMissions.find((mission) => mission.can_dock) ?? null;
  const pendingRescueScanMission = hasActiveRescueTow
    ? null
    : activeRescueMissions.find((mission) => mission.can_scan)
      ?? activeRescueMissions.find((mission) => !mission.coordinate && !mission.towing && !mission.returning)
      ?? null;
  const pendingFoundRescueMissions = activeRescueMissions.filter(
    (mission) => Boolean(mission.coordinate) && !mission.towing && !mission.returning,
  );
  const foundRescueMissions = pendingFoundRescueMissions.filter((mission) => !mission.can_dock);
  const hasPendingRescueTarget = pendingFoundRescueMissions.length > 0;
  const canRecover = Boolean(selectedProbe && deployed && isRecoverableHere(selectedProbe, currentLocation));
  const canDeploy = Boolean(
    selectedProbe
    && selectedProbe.status === "integrated"
    && selectedProbe.probe_type !== "rescue"
    && selectedProbe.remaining_life_cycles > 0
    && selectedProbe.contents.length === 0
    && currentLocation,
  );
  const canUnload = Boolean(
    selectedProbe
    && (selectedProbe.status === "integrated" || selectedProbe.status === "stored")
    && selectedProbe.contents.length > 0
  );
  const canDiscardContents = Boolean(
    selectedProbe
    && (selectedProbe.status === "integrated" || selectedProbe.status === "stored")
    && selectedProbe.contents.length > 0,
  );
  const canUninstall = Boolean(
    selectedProbe
    && selectedProbe.status === "integrated"
    && (selectedProbe.contents.length === 0 || selectedProbe.remaining_life_cycles <= 0)
    && (
      selectedProbe.probe_type !== "rescue"
      || (!hasActiveRescueTow && !hasPendingRescueTarget)
    ),
  );

  async function execute(operation: Operation, probe: ProbeInstanceSummary, cycles?: number) {
    if (busy) return;
    setBusy(probe.id);
    setCyclePickerProbeId(null);
    setError(null);
    try {
      let response: { data: unknown; error: { message: string } | null };
      if (operation === "deploy") {
        if (!Number.isInteger(cycles) || !cycles || cycles < 1 || cycles > Math.min(5, probe.remaining_life_cycles)) return;
        response = await supabase.rpc("deploy_probe", { p_probe_instance_id: probe.id, p_cycles: cycles });
      } else if (operation === "retrieve") {
        response = await supabase.rpc("retrieve_probe", { p_probe_instance_id: probe.id });
      } else if (operation === "unload") {
        response = await supabase.rpc("unload_probe", { p_probe_instance_id: probe.id });
      } else if (operation === "restore") {
        response = await supabase.rpc("integrate_stored_probe_to_mdas", { p_probe_instance_id: probe.id });
      } else {
        response = await supabase.rpc("integrate_probe_to_mdas", { p_probe_code: probe.probe_code, p_quantity: 1 });
      }
      if (response.error) {
        setError(backendErrorMessage(response.error, response.error.message));
        return;
      }
      const result = response.data as {
        error?: string;
        transferred?: unknown[];
        normalized_residuals?: unknown[];
      } | null;
      if (result?.error) {
        setError(result.error);
        return;
      }
      if (
        operation === "unload"
        && result
        && Array.isArray(result.transferred)
        && result.transferred.length === 0
        && (!Array.isArray(result.normalized_residuals) || result.normalized_residuals.length === 0)
      ) {
        setError("No hay capacidad compatible para descargar el contenido.");
        return;
      }
      await refresh();
      onShipUpdated();
    } catch (cause) {
      setError(backendErrorMessage(cause, "No se pudo completar la operación de la sonda."));
    } finally {
      setBusy(null);
    }
  }

  async function runRescueOperation(
    operation: "scan" | "dock",
    mission: ActiveRescueMission,
  ) {
    if (busy) return;
    setBusy(selectedProbe?.id ?? ("rescue:" + mission.id));
    setError(null);
    const source = mission.mission_type === "npc_rescue" ? "npc" : "ship";
    const rpc = operation === "scan" ? "scan_rescue_mission" : "dock_rescue_mission";
    try {
      const { data, error: requestError } = await supabase.rpc(rpc, {
        p_mission_id: mission.id,
        p_source: source,
      });
      if (requestError) {
        const message = requestError.message.includes("RESCUE_SCAN_REQUIRED")
          ? "Debes sondear la señal antes de acoplar."
          : requestError.message.includes("RESCUE_SCAN_REQUIRES_DOCKED_PLANET")
            ? "Debes estar en el planeta de referencia para sondear."
            : requestError.message.includes("RESCUE_COORDINATE_NOT_REACHED")
              ? "La nave no está en la coordenada de rescate."
              : requestError.message.includes("RESCUE_PROBE_COOLDOWN")
                ? "El siguiente sondeo aún no está disponible."
                : requestError.message.includes("PROBE_LIFE_EXHAUSTED")
                  ? "La sonda agotó su vida útil."
                  : requestError.message.includes("RESCUE_PROBE_REQUIRED")
                    ? "La sonda de rescate no está integrada en el MDAS."
                : requestError.message.includes("RESCUE_NOT_READY_TO_RETURN")
                  ? "La nave de rescate no está acoplada o ya inició el regreso."
                  : requestError.message.includes("RESCUE_TOW_CAPACITY_OCCUPIED")
                    ? "Ya estás remolcando otra nave de rescate."
                    : requestError.message.includes("RESCUE_TOW_TRAVEL_NOT_ATTACHED")
                      || requestError.message.includes("NPC_RESCUE_TOW_TRAVEL_NOT_ATTACHED")
                      ? "No se pudo asociar la nave remolcada al viaje de regreso."
                      : requestError.message.includes("RESCUE_MISSION_NOT_AVAILABLE_OR_NOT_ACCEPTED")
                        || requestError.message.includes("MISSION_NOT_AVAILABLE_OR_NOT_ACCEPTED")
                        ? "La misión de rescate ya no está disponible o no está en tu registro."
                        : requestError.message.includes("NO_FUEL_TO_MOVE")
                          ? "Necesitas combustible para iniciar el regreso."
                          : backendErrorMessage(requestError, "No se pudo completar la operación de rescate.");
        setError(message);
        return;
      }
      const result = data as {
        found?: boolean;
        coordinate?: string | null;
      } | null;
      if (operation === "scan" && result?.found && result.coordinate) {
        onRescueDiscovered({ ...mission, coordinate: result.coordinate });
      }
      await refresh();
      onShipUpdated();
    } catch (cause) {
      setError(backendErrorMessage(cause, "No se pudo completar la operación de rescate."));
    } finally {
      setBusy(null);
    }
  }

  async function discardContents(probe: ProbeInstanceSummary) {
    if (busy || probe.contents.length === 0 || probe.status === "deployed") return;
    setBusy(probe.id);
    setError(null);
    try {
      const { error: requestError } = await supabase.rpc("discard_probe_contents", {
        p_probe_instance_id: probe.id,
      });
      if (requestError) {
        setError(backendErrorMessage(requestError, requestError.message));
        return;
      }
      await refresh();
      onShipUpdated();
    } catch (cause) {
      setError(backendErrorMessage(cause, "No se pudo descartar el contenido de la sonda."));
    } finally {
      setBusy(null);
    }
  }

  async function discardBrokenProbe(probe: ProbeInstanceSummary) {
    if (
      busy
      || probe.status !== "stored"
      || probe.remaining_life_cycles > 0
      || probe.contents.length > 0
    ) return;
    setBusy(probe.id);
    setError(null);
    try {
      const { error: requestError } = await supabase.rpc("discard_broken_stored_probe", {
        p_probe_instance_id: probe.id,
      });
      if (requestError) {
        setError(backendErrorMessage(requestError, requestError.message));
        return;
      }
      await refresh();
      onShipUpdated();
    } catch (cause) {
      setError(backendErrorMessage(cause, "No se pudo eliminar la sonda agotada."));
    } finally {
      setBusy(null);
    }
  }

  async function uninstallProbe(probe: ProbeInstanceSummary) {
    if (
      busy
      || (probe.probe_type === "rescue" && (hasActiveRescueTow || hasPendingRescueTarget))
      || probe.status !== "integrated"
      || (probe.contents.length > 0 && probe.remaining_life_cycles > 0)
    ) return;
    setBusy(probe.id);
    setError(null);
    try {
      const { error: requestError } = await supabase.rpc("uninstall_probe_from_mdas", {
        p_probe_instance_id: probe.id,
      });
      if (requestError) {
        setError(
          requestError.message.includes("RESCUE_PROBE_LOCKED_WHILE_TOWING")
            ? "No puedes desinstalar la sonda de rescate mientras haya una nave localizada o remolcada."
            : backendErrorMessage(requestError, requestError.message),
        );
        return;
      }
      setSelectedProbeId(null);
      await refresh();
      onShipUpdated();
    } catch (cause) {
      setError(backendErrorMessage(cause, "No se pudo desinstalar la sonda."));
    } finally {
      setBusy(null);
    }
  }

  async function integrateFromInventory(probe: ProbeInventoryItem) {
    if (busy || !mdas) return;
    const compatible = mdas.supported_probe_types.includes(probe.probe_type);
    const occupied = mdas.slots.length;
    if (!compatible || occupied >= mdas.probe_capacity) return;
    setBusy("inventory:" + probe.probe_code);
    setError(null);
    const { data, error: requestError } = await supabase.rpc("integrate_probe_to_mdas", {
      p_probe_code: probe.probe_code,
      p_quantity: 1,
    });
    if (requestError || (data as { error?: string } | null)?.error) {
      setError(requestError ? backendErrorMessage(requestError, requestError.message) : String((data as { error: string }).error));
    } else {
      await refresh();
      onShipUpdated();
    }
    setBusy(null);
  }

  const selectedBusy = Boolean(selectedProbe && busy === selectedProbe.id);
  const availableCycles = selectedProbe ? Math.min(5, selectedProbe.remaining_life_cycles) : 0;
  const compatibleStoredProbes = mdas && loadout
    ? loadout.stored_probe_instances.filter((probe) => mdas.supported_probe_types.includes(probe.probe_type))
    : [];

  if (loading && !loadout) {
    return <div className="probe-management"><div className="probe-management__loading"><LoaderCircle size={19} /></div></div>;
  }
  if (!loadout || loadout.mdas_modules.length === 0) {
    return <div className="probe-management"><div className="probe-management__empty"><SatelliteDish size={24} /></div></div>;
  }

  return (
    <section className="probe-management" aria-label="Gestión de sondas">
      <header className="probe-management__header">
        <div className="probe-management__module">
          <SatelliteDish size={19} />
          <strong>{mdas?.name ?? "MDAS"}</strong>
        </div>
        <strong className="probe-management__occupancy">{mdas?.slots.length ?? 0} / {mdas?.probe_capacity ?? 0}</strong>
      </header>

      {loadout.mdas_modules.length > 1 ? (
        <div className="probe-management__mdas-switch">
          {loadout.mdas_modules.map((item) => (
            <button type="button" key={item.id} className={item.id === mdas?.id ? "is-active" : ""}
              onClick={() => { setSelectedMdasId(item.id); setSelectedProbeId(item.slots[0]?.instance.id ?? null); }}>
              <SatelliteDish size={14} />
            </button>
          ))}
        </div>
      ) : null}

      <div className="probe-management__slots">
        {slots.map(({ slotNumber, slot }) => (
          <button type="button" key={slotNumber}
            className={"probe-management__slot" + (slot ? " is-occupied" : " is-empty") + (slot?.instance.id === selectedProbeId ? " is-selected" : "")}
            aria-label={slot ? "Seleccionar sonda " + slotNumber : "Posición vacía " + slotNumber}
            onClick={() => { setSelectedProbeId(slot?.instance.id ?? null); setCyclePickerProbeId(null); }}>
            <span>{slotNumber}</span>
            {slot ? <Satellite size={19} /> : <Plus size={17} />}
            {slot ? <i className={"is-" + (slot.instance.status === "deployed" ? "deployed" : slot.instance.remaining_life_cycles > 0 ? "ready" : "spent")} /> : null}
          </button>
        ))}
      </div>

      {selectedProbe ? (
        <article className="probe-management__detail">
          <div className="probe-management__detail-head">
            <div>
              <strong>{selectedProbe.probe_name}</strong>
              <span>{formatProbeType(selectedProbe.probe_type)}</span>
            </div>
            <span className={"probe-management__state is-" + (deployed ? "deployed" : selectedProbe.remaining_life_cycles > 0 ? "ready" : "spent")}>
              {deployed ? "●" : selectedProbe.remaining_life_cycles > 0 ? "●" : "○"}
            </span>
          </div>

          <div className="probe-management__metrics">
            <div><span>{formatDisplayNumber(selectedProbe.remaining_life_cycles)} / {formatDisplayNumber(selectedProbe.life_capacity_cycles)}</span></div>
            <div><span>{formatDisplayNumber(selectedProbe.used_capacity_m3)} / {formatDisplayNumber(selectedProbe.capacity_m3)} m³</span></div>
          </div>
          <div className="probe-management__meter is-cargo"><span style={{ width: (selectedProbe.capacity_m3 > 0 ? selectedProbe.used_capacity_m3 / selectedProbe.capacity_m3 * 100 : 0) + "%" }} /></div>

          {deployed ? (
            <>
              <div className="probe-management__location">
                <span><Galaxy size={13} aria-hidden="true" />{formatAxisCoordinate(selectedProbe.deployed_system_x)}, {formatAxisCoordinate(selectedProbe.deployed_system_y)}, {formatAxisCoordinate(selectedProbe.deployed_system_z)}</span>
                <span><Earth size={13} aria-hidden="true" />{selectedProbe.deployed_planet_name ?? selectedProbe.deployed_planet_number}</span>
                <span><LandPlot size={13} aria-hidden="true" />{selectedProbe.deployed_coordinate}</span>
              </div>
              <div className="probe-management__cycles">
                {selectedProbe.deployment_cycles_completed} / {selectedProbe.deployment_cycles_planned ?? 0}
              </div>
            </>
          ) : null}

          {selectedProbe.contents.length > 0 ? (
            <div className="probe-management__contents">
              {selectedProbe.contents.map((item) => (
                <div key={item.good_code}><span>{item.name}</span><strong>{formatDisplayNumber(item.quantity)} {item.quantity_unit}</strong></div>
              ))}
            </div>
          ) : null}

          {selectedProbe.probe_type === "rescue" && foundRescueMissions.map((mission) => {
            const atReferencePlanet = mission.reference_planet_number === travelContext.originPlanetNumber;
            const estimate = atReferencePlanet && travelContext.system
              ? estimateInterplanetaryTravel({
                  coordinate: mission.coordinate!,
                  originPlanetNumber: travelContext.originPlanetNumber,
                  planets: travelContext.planets,
                  system: travelContext.system,
                  travelConfig: travelContext.travelConfig,
                  activeCrewCount: travelContext.activeCrewCount,
                  now: travelContext.now,
                })
              : null;
            const canStart = Boolean(
              travelContext.canStart && atReferencePlanet && estimate,
            );

            return (
              <div className="probe-management__rescue-target" key={mission.id}>
                <div className="probe-management__location">
                  <span><Earth size={13} aria-hidden="true" />{mission.reference_planet_name}</span>
                  <span aria-hidden="true">|</span>
                  <span><LandPlot size={13} aria-hidden="true" />{mission.coordinate}</span>
                </div>
                <div className="probe-management__rescue-estimates">
                  <div><Clock size={12} aria-hidden="true" /><strong>{estimate ? formatInterplanetaryTravelDuration(estimate.durationSeconds) : "—"}</strong></div>
                  <div><Fuel size={12} aria-hidden="true" /><strong>{estimate ? formatFuelQuantity(estimate.fuel) : "—"}</strong></div>
                  <div><Utensils size={12} aria-hidden="true" /><strong>{estimate ? formatDisplayNumber(estimate.food) + " U" : "—"}</strong></div>
                  <div><Droplets size={12} aria-hidden="true" /><strong>{estimate ? formatDisplayNumber(estimate.water) + " L" : "—"}</strong></div>
                </div>
                <button
                  type="button"
                  className="hangar-confirm-button probe-management__rescue-start"
                  disabled={!canStart || busy !== null}
                  onClick={() => onStartRescueTravel(mission.coordinate!)}
                >
                  Rescatar
                </button>
              </div>
            );
          })}

          {cyclePickerProbeId === selectedProbe.id ? (
            <div className="probe-management__cycle-picker" aria-label="Ciclos de despliegue">
              {Array.from({ length: availableCycles }, (_, index) => index + 1).map((cycles) => (
                <button type="button" key={cycles} disabled={busy !== null}
                  onClick={() => void execute("deploy", selectedProbe, cycles)}>
                  <span className="probe-management__cycle-option"><Circle size={24} strokeWidth={1.5} /><span>{cycles}</span></span>
                </button>
              ))}
              <button type="button" className="is-cancel" aria-label="Cancelar" onClick={() => setCyclePickerProbeId(null)}><X size={15} /></button>
            </div>
          ) : null}

          <div className="probe-management__actions">
            {selectedProbe.probe_type === "rescue" ? (
              <>
                {pendingRescueDockMission ? (
                  <button type="button" title="Acoplar nave de rescate" aria-label="Acoplar nave de rescate"
                    disabled={busy !== null}
                    onClick={() => void runRescueOperation("dock", pendingRescueDockMission)}>
                    <Satellite size={18} />
                  </button>
                ) : pendingRescueScanMission ? (
                  <button
                    type="button"
                    title={pendingRescueScanMission.can_scan
                      ? "Sondear"
                      : pendingRescueScanMission.next_scan_at && Date.parse(pendingRescueScanMission.next_scan_at) > travelContext.now
                        ? "Sondeo disponible en " + formatInterplanetaryTravelDuration((Date.parse(pendingRescueScanMission.next_scan_at) - travelContext.now) / 1000)
                        : "Sondeo no disponible en esta ubicación"}
                    aria-label="Sondear"
                    disabled={busy !== null || !pendingRescueScanMission.can_scan}
                    onClick={() => void runRescueOperation("scan", pendingRescueScanMission)}>
                    <Radar size={18} />
                  </button>
                ) : null}
                {canUninstall ? (
                  <button type="button" title="Desinstalar sonda" aria-label="Desinstalar sonda"
                    disabled={busy !== null} onClick={() => void uninstallProbe(selectedProbe)}>
                    <SquareChevronsDown size={18} />
                  </button>
                ) : null}
              </>
            ) : (
              <>
                <button type="button" title="Desplegar" aria-label="Desplegar"
                  disabled={!canDeploy || busy !== null} onClick={() => setCyclePickerProbeId(selectedProbe.id)}>
                  <SatelliteDish size={18} />
                </button>
                <button type="button" title="Recuperar" aria-label="Recuperar"
                  disabled={!canRecover || busy !== null} onClick={() => void execute("retrieve", selectedProbe)}>
                  <RotateCcw size={18} />
                </button>
                <button type="button" title="Descargar al inventario" aria-label="Descargar al inventario"
                  disabled={!canUnload || busy !== null} onClick={() => void execute("unload", selectedProbe)}>
                  <PackageOpen size={18} />
                </button>
                {canDiscardContents ? (
                  <button type="button" title="Descartar contenido" aria-label="Descartar contenido"
                    disabled={busy !== null} onClick={() => void discardContents(selectedProbe)}>
                    <Trash2 size={17} />
                  </button>
                ) : null}
                {canUninstall ? (
                  <button type="button" title="Desinstalar sonda" aria-label="Desinstalar sonda"
                    disabled={busy !== null} onClick={() => void uninstallProbe(selectedProbe)}>
                    <SquareChevronsDown size={18} />
                  </button>
                ) : null}
              </>
            )}
          </div>
          {selectedBusy ? <div className="probe-management__busy"><LoaderCircle size={15} /></div> : null}
        </article>
      ) : (
        <div className="probe-management__empty-detail"><Satellite size={24} /></div>
      )}

      {mdas && loadout.probe_inventory.some((probe) => mdas.supported_probe_types.includes(probe.probe_type)) ? (
        <div className="probe-management__inventory">
          <div className="probe-management__inventory-head"><strong>+</strong><span>{loadout.probe_inventory.reduce((sum, item) => sum + item.quantity, 0)} U</span></div>
          {loadout.probe_inventory.filter((probe) => mdas.supported_probe_types.includes(probe.probe_type)).map((probe) => (
            <button type="button" key={probe.probe_code} disabled={busy !== null || mdas.slots.length >= mdas.probe_capacity}
              onClick={() => void integrateFromInventory(probe)}>
              <Plus size={15} /><span>{probe.name}</span><strong>{probe.quantity} U</strong>
            </button>
          ))}
        </div>
      ) : null}

      {compatibleStoredProbes.length > 0 ? (
        <div className="probe-management__inventory">
          <div className="probe-management__inventory-head"><strong><Satellite size={15} /></strong><span>{loadout.stored_probe_instances.length}</span></div>
          {compatibleStoredProbes.map((probe) => (
            <div className="probe-management__stored-row" key={probe.id}>
              <button type="button" disabled={busy !== null || (mdas?.slots.length ?? 0) >= (mdas?.probe_capacity ?? 0) || probe.remaining_life_cycles <= 0}
                onClick={() => void execute("restore", probe)}>
                <Check size={15} /><span>{probe.probe_name}</span><strong>{probe.remaining_life_cycles} ciclos</strong>
              </button>
              {probe.contents.length > 0 ? (
                <button type="button" className="probe-management__discard"
                  title="Descartar contenido" aria-label={"Descartar contenido de " + probe.probe_name}
                  disabled={busy !== null}
                  onClick={() => void discardContents(probe)}>
                  <Trash2 size={15} />
                </button>
              ) : probe.remaining_life_cycles <= 0 ? (
                <button type="button" className="probe-management__discard"
                  title="Eliminar sonda agotada" aria-label={"Eliminar sonda agotada " + probe.probe_name}
                  disabled={busy !== null}
                  onClick={() => void discardBrokenProbe(probe)}>
                  <Trash2 size={15} />
                </button>
              ) : null}
            </div>
          ))}
        </div>
      ) : null}
      {error ? <p className="probe-management__error" role="alert">{error}</p> : null}
    </section>
  );
}
