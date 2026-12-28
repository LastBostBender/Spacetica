import { useCallback, useEffect, useRef, useState } from "react";
import { Ban, Check, ClipboardClock, ClipboardList, ClipboardPenLine, MapPin, Package, RefreshCw, X } from "lucide-react";
import { ModuleHeader } from "../ModuleHeader";
import { supabase } from "../../lib/supabase";
import { useAuth } from "../../hooks/useAuth";
import { backendErrorMessage, isAuthOrRateLimitError } from "../../lib/backendErrors";
import { CreditAmount } from "../CreditAmount";
import { ModuleLoadingState } from "../ModuleLoadingState";

type Mission = {
  id: string;
  mission_name: string;
  description: string;
  good_name: string;
  quantity_unit: string;
  quantity: number;
  delivered_quantity: number;
  reward_credits: number;
  destination_name: string;
  system_x: number;
  system_y: number;
  system_z: number;
};

export type RescueMission = {
  id: string;
  ship_name: string;
  captain_name: string;
  reference_planet_number: number;
  reference_planet_name: string;
  coordinate: string;
  side: "inner" | "outer";
  stranded_at: string;
  deadline_at: string;
  reward_credits: number;
  accepted_at?: string | null;
  can_dock?: boolean;
  towing?: boolean;
  returning?: boolean;
};

export type RescueMissionTarget = {
  id: string;
  coordinate: string;
  side: "inner" | "outer";
  reference_planet_number: number;
  mission_type?: "npc_rescue" | "ship_rescue";
};

export type NpcRescueMission = {
  id: string;
  mission_name: string;
  description: string;
  system_x: number;
  system_y: number;
  system_z: number;
  ship_name: string;
  generation: number;
  hull_integrity: number;
  condition_class: "operational" | "damaged" | "critical";
  reference_planet_number: number;
  reference_planet_name: string;
  coordinate: string | null;
  side: "inner" | "outer";
  reward_credits: number;
  accepted_at?: string | null;
  towing: boolean;
  returning: boolean;
  can_dock: boolean;
};

type Board = {
  system: { name: string; x: number; y: number; z: number };
  is_at_jump_port: boolean;
  available_missions: Mission[];
  active_missions: Mission[];
  available_rescue_missions: RescueMission[];
  active_rescue_missions: RescueMission[];
  available_npc_rescue_missions: NpcRescueMission[];
  active_npc_rescue_missions: NpcRescueMission[];
  active_missions_count: number;
  active_mission_limit: number;
};

export type StrandedShipPosition = Pick<
  RescueMission,
  "reference_planet_number" | "reference_planet_name" | "coordinate" | "side" | "stranded_at" | "deadline_at"
>;

export type RescueMissionBoard = Pick<Board, "available_rescue_missions" | "active_rescue_missions"> & {
  stranded_ship_position: StrandedShipPosition | null;
  rescue_probe_installed: boolean;
  rescue_targets: RescueMissionTarget[];
};
type DemandBoard = Omit<Board, "available_rescue_missions" | "active_rescue_missions">;

function axis(value: number): string {
  if (value === 0) return "A";
  return (value < 0 ? "-" : "") + String.fromCharCode(65 + Math.abs(value));
}

function missionQuantityUnit(unit: string, quantity: number): string {
  if (unit === "kg") return "kg";
  if (unit === "L") return "L";
  if (unit === "package") return quantity === 1 ? "paquete" : "paquetes";
  return quantity === 1 ? "unidad" : "unidades";
}

function coordinate(x: number, y: number, z: number): string {
  return "[" + axis(x) + ", " + axis(y) + ", " + axis(z) + "]";
}

function formatCountdown(seconds: number): string {
  const safeSeconds = Math.max(0, seconds);
  const hours = Math.floor(safeSeconds / 3600);
  const minutes = Math.floor((safeSeconds % 3600) / 60);
  const remainingSeconds = safeSeconds % 60;
  return [hours, minutes, remainingSeconds]
    .map((value) => String(value).padStart(2, "0"))
    .join(":");
}

function rescueSecondsRemaining(mission: RescueMission, now: number): number {
  const deadline = Date.parse(mission.deadline_at);
  if (!Number.isFinite(deadline)) return 0;
  return Math.max(0, Math.ceil((deadline - now) / 1000));
}

function RescueMissionCard({
  mission,
  now,
  accepted,
  busy,
  onAccept,
  onReject,
  onDock,
  onReturn,
}: {
  mission: RescueMission;
  now: number;
  accepted: boolean;
  busy: boolean;
  onAccept?: (mission: RescueMission) => void;
  onReject?: (mission: RescueMission) => void;
  onDock?: (mission: RescueMission) => void;
  onReturn?: (mission: RescueMission) => void;
}) {
  const remaining = rescueSecondsRemaining(mission, now);

  return (
    <article className="mission-card mission-card--rescue">
      <div className="mission-card__heading">
        <div className="mission-card__identity">
          <h3>Rescatar a {mission.ship_name}</h3>
          <span>Capitán {mission.captain_name}</span>
        </div>
        <strong className="mission-card__reward"><CreditAmount value={mission.reward_credits} iconSize={9} /></strong>
      </div>
      {!mission.towing ? (
        <div className="mission-card__rescue-timer">
          <span>Tiempo de rescate</span>
          <strong>{formatCountdown(remaining)}</strong>
        </div>
      ) : null}
      <p className="mission-card__destination">
        <MapPin size={12} />
        {mission.reference_planet_name} · {mission.coordinate} · {mission.side === "inner" ? "Hacia el Sol" : "Hacia el exterior"}
      </p>
      <p className="mission-card__rescue-description">
        La nave del capitán {mission.captain_name}, {mission.ship_name}, se ha quedado varada.
      </p>
      {accepted ? (
        <div className="mission-card__rescue-actions">
          <span className="mission-card__rescue-status">
            {mission.returning ? "Regresando" : mission.towing ? "Nave acoplada" : "En tu registro"}
          </span>
          {mission.can_dock ? (
            <button type="button" className="mission-card__rescue-accept"
              disabled={busy || remaining <= 0} onClick={() => onDock?.(mission)}>
              {busy ? "Procesando…" : "Acoplar"}
            </button>
          ) : null}
          {mission.towing && !mission.returning ? (
            <button type="button" className="mission-card__rescue-accept"
              disabled={busy} onClick={() => onReturn?.(mission)}>
              {busy ? "Procesando…" : "Regresar"}
            </button>
          ) : null}
        </div>
      ) : (
        <div className="mission-card__rescue-actions">
          <button
            type="button"
            className="mission-card__rescue-accept"
            disabled={busy || remaining <= 0}
            onClick={() => onAccept?.(mission)}
          >
            {busy ? "Procesando…" : remaining <= 0 ? "Plazo vencido" : <><Check size={13} /> Aceptar</>}
          </button>
          <button
            type="button"
            className="mission-card__rescue-reject"
            disabled={busy || remaining <= 0}
            onClick={() => onReject?.(mission)}
          >
            <X size={12} /> Rechazar
          </button>
        </div>
      )}
    </article>
  );
}


function NpcRescueMissionCard({
  mission,
  accepted,
  busy,
  canAccept,
  onAccept,
  onDock,
  onReturn,
}: {
  mission: NpcRescueMission;
  accepted: boolean;
  busy: boolean;
  canAccept: boolean;
  onAccept?: (mission: NpcRescueMission) => void;
  onDock?: (mission: NpcRescueMission) => void;
  onReturn?: (mission: NpcRescueMission) => void;
}) {
  const conditionLabel = mission.condition_class === "critical"
    ? "Estado crítico"
    : mission.condition_class === "damaged" ? "Dañada" : "Operativa";

  return (
    <article className="mission-card mission-card--rescue">
      <div className="mission-card__heading">
        <div className="mission-card__identity">
          <h3>{mission.mission_name}</h3>
          <span>Gen {mission.generation} · {conditionLabel} · {mission.hull_integrity}%</span>
        </div>
        <strong className="mission-card__reward"><CreditAmount value={mission.reward_credits} iconSize={9} /></strong>
      </div>
      <p className="mission-card__destination">
        <MapPin size={12} />
        {mission.reference_planet_name} · {coordinate(mission.system_x, mission.system_y, mission.system_z)}
        {mission.coordinate
          ? " · " + mission.coordinate + " · " + (mission.side === "inner" ? "Hacia el Sol" : "Hacia el exterior")
          : " · Sonda de rescate requerida"}
      </p>
      <p className="mission-card__rescue-description">
        {mission.returning
          ? "El remolque está en curso. El rescate se completará al llegar a un planeta."
          : mission.towing
            ? "La nave está acoplada. Inicia el regreso para completar el rescate."
            : "Localiza la nave con la sonda especializada, acóplala y remólcala hasta un planeta."}
      </p>
      {accepted ? (
        <div className="mission-card__rescue-actions">
          <span className="mission-card__rescue-status">
            {mission.returning ? "Remolcando" : mission.towing ? "Acoplada" : "En tu registro"}
          </span>
          {mission.can_dock ? (
            <button type="button" className="mission-card__rescue-accept"
              disabled={busy} onClick={() => onDock?.(mission)}>
              {busy ? "Procesando…" : "Acoplar"}
            </button>
          ) : null}
          {mission.towing && !mission.returning ? (
            <button type="button" className="mission-card__rescue-accept"
              disabled={busy} onClick={() => onReturn?.(mission)}>
              {busy ? "Procesando…" : "Iniciar remolque"}
            </button>
          ) : null}
        </div>
      ) : (
        <div className="mission-card__rescue-actions">
          <button type="button" className="mission-card__rescue-accept"
            disabled={!canAccept || busy} onClick={() => onAccept?.(mission)}>
            {busy ? "Procesando…" : <><Check size={13} /> Aceptar misión</>}
          </button>
        </div>
      )}
    </article>
  );
}

function errorText(error: unknown): string {
  const message = error && typeof error === "object" && "message" in error
    ? String((error as { message?: unknown }).message ?? "")
    : typeof error === "string" ? error : "";
  if (message.includes("RESCUE_MISSION_EXPIRED")) return "El plazo de rescate ha terminado.";
  if (message.includes("RESCUE_MISSION_NOT_AVAILABLE")) return "La señal ya no está disponible.";
  if (message.includes("RESCUE_MISSION_REJECTED")) return "Ya rechazaste esta señal.";
  if (message.includes("RESCUE_MISSION_ALREADY_ACCEPTED")) return "Ya aceptaste esta señal.";
  if (message.includes("RESCUE_PROBE_REQUIRED")) return "La nave necesita una sonda de exploración y rescate instalada en el MDAS.";
  if (message.includes("RESCUE_COORDINATE_NOT_REACHED")) return "La nave no está en la coordenada de rescate.";
  if (message.includes("RESCUE_MISSION_NOT_AVAILABLE_OR_NOT_ACCEPTED")) return "La señal ya no está disponible o no está en tu registro.";
  if (message.includes("RESCUE_NOT_READY_TO_RETURN")) return "La nave no está acoplada o ya inició el regreso.";
  if (message.includes("NPC_RESCUE_TARGET_NOT_AVAILABLE")) return "La nave NPC ya no está disponible para el acoplamiento.";
  if (message.includes("NPC_RESCUE_TOW_TRAVEL_NOT_ATTACHED")) return "No se pudo asociar el remolque al viaje de regreso.";
  if (message.includes("RESCUE_TOW_CAPACITY_OCCUPIED")) return "La nave ya está remolcando otra nave de rescate.";
  if (message.includes("MISSION_ACTIVE_LIMIT_REACHED")) return "Ya tienes cinco contratos activos.";
  if (message.includes("MISSION_NOT_AVAILABLE")) return "La oferta ya no está disponible. El tablón se actualizará.";
  if (message.includes("SHIP_NOT_AT_JUMP_PORT")) return "Debes estar acoplado en el puerto de salto para aceptar contratos.";
  if (message.includes("INSUFFICIENT_CREDITS_FOR_CANCELLATION")) return "No tienes créditos suficientes para pagar la cancelación.";
  if (message.includes("MISSION_NOT_FOUND_OR_NOT_OWNED")) return "El contrato ya no está activo.";
  if (message.includes("SHIP_NOT_FOUND")) return "No se encontró una nave asociada a esta cuenta.";
  return backendErrorMessage(error, "No se pudo completar la operación. Vuelve a intentarlo.");
}

export function MissionsPanel({
  onMissionChanged,
  now,
  planetName,
  systemCoordinate,
  rescueBoard,
  onRescueBoardChanged,
}: {
  onMissionChanged: () => void;
  onRescueBoardChanged: (board: RescueMissionBoard) => void;
  now: number;
  planetName: string;
  systemCoordinate: string;
  rescueBoard: RescueMissionBoard;
}) {
  const { authRevision } = useAuth();
  const [demandBoard, setDemandBoard] = useState<DemandBoard | null>(null);
  const board: Board | null = demandBoard ? { ...demandBoard, ...rescueBoard } : null;
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [busyId, setBusyId] = useState<string | null>(null);
  const [confirmCancelId, setConfirmCancelId] = useState<string | null>(null);
  const [missionView, setMissionView] = useState<"lore" | "scheduled">("lore");
  const syncing = useRef(false);
  const mounted = useRef(false);
  const busyRef = useRef(false);
  const authBlocked = useRef(false);

  const loadBoard = useCallback(async (silent = false) => {
    if (syncing.current || authBlocked.current) return;
    syncing.current = true;
    if (!silent && mounted.current) setLoading(true);

    try {
      const { data, error: requestError } = await supabase.rpc("get_planetary_demand_board");
      if (!mounted.current) return;

      if (requestError) {
        setError(errorText(requestError));
        if (isAuthOrRateLimitError(requestError)) authBlocked.current = true;
        if (!silent) setDemandBoard(null);
      } else {
        setDemandBoard(data as unknown as DemandBoard);
        setError(null);
      }
    } catch (requestError) {
      if (mounted.current) {
        setError(errorText(requestError));
        if (isAuthOrRateLimitError(requestError)) authBlocked.current = true;
        if (!silent) setDemandBoard(null);
      }
    } finally {
      if (mounted.current) setLoading(false);
      syncing.current = false;
    }
  }, []);

  useEffect(() => {
    mounted.current = true;
    authBlocked.current = false;
    void loadBoard();
    const timer = window.setInterval(() => {
      if (
        !busyRef.current &&
        !authBlocked.current &&
        document.visibilityState === "visible"
      ) void loadBoard(true);
    }, 15_000);
    return () => {
      mounted.current = false;
      window.clearInterval(timer);
    };
  }, [loadBoard, authRevision]);

  async function accept(mission: Mission) {
    busyRef.current = true;
    setBusyId(mission.id);
    setError(null);
    setNotice(null);
    const { error: actionError } = await supabase.rpc("accept_planetary_demand_mission", {
      p_mission_id: mission.id,
    });
    if (actionError) {
      setError(errorText(actionError));
      if (isAuthOrRateLimitError(actionError)) authBlocked.current = true;
    } else {
      setNotice("Contrato aceptado: " + mission.mission_name + ".");
      await loadBoard(true);
      onMissionChanged();
    }
    busyRef.current = false;
    setBusyId(null);
  }

  const refreshRescueBoard = useCallback(async () => {
    const { data, error: requestError } = await supabase.rpc("get_ship_rescue_missions_board");
    if (requestError) {
      setError(errorText(requestError));
      if (isAuthOrRateLimitError(requestError)) authBlocked.current = true;
      return false;
    }
    const nextBoard = data as unknown as RescueMissionBoard | null;
    onRescueBoardChanged({
      available_rescue_missions: nextBoard?.available_rescue_missions ?? [],
      active_rescue_missions: nextBoard?.active_rescue_missions ?? [],
      stranded_ship_position: nextBoard?.stranded_ship_position ?? null,
      rescue_probe_installed: nextBoard?.rescue_probe_installed ?? false,
      rescue_targets: nextBoard?.rescue_targets ?? [],
    });
    return true;
  }, [onRescueBoardChanged]);

  async function acceptRescue(mission: RescueMission) {
    busyRef.current = true;
    setBusyId("rescue:" + mission.id);
    setError(null);
    setNotice(null);
    try {
      const { error: actionError } = await supabase.rpc("accept_ship_rescue_mission", {
        p_mission_id: mission.id,
      });
      if (actionError) {
        setError(errorText(actionError));
        if (isAuthOrRateLimitError(actionError)) authBlocked.current = true;
      } else {
        setNotice("Señal de rescate añadida a tu registro: " + mission.ship_name + ".");
        await refreshRescueBoard();
        onMissionChanged();
      }
    } catch (actionError) {
      setError(errorText(actionError));
    } finally {
      busyRef.current = false;
      setBusyId(null);
    }
  }

  async function dockRescue(mission: RescueMission) {
    busyRef.current = true;
    setBusyId("rescue:" + mission.id);
    setError(null);
    setNotice(null);
    try {
      const { error: actionError } = await supabase.rpc("dock_ship_rescue_mission", {
        p_mission_id: mission.id,
      });
      if (actionError) {
        setError(errorText(actionError));
        if (isAuthOrRateLimitError(actionError)) authBlocked.current = true;
      } else {
        await refreshRescueBoard();
        onMissionChanged();
      }
    } catch (actionError) {
      setError(errorText(actionError));
    } finally {
      busyRef.current = false;
      setBusyId(null);
    }
  }

  async function returnRescue(mission: RescueMission) {
    busyRef.current = true;
    setBusyId("rescue:" + mission.id);
    setError(null);
    setNotice(null);
    try {
      const { error: actionError } = await supabase.rpc("start_ship_rescue_return", {
        p_mission_id: mission.id,
      });
      if (actionError) {
        setError(errorText(actionError));
        if (isAuthOrRateLimitError(actionError)) authBlocked.current = true;
      } else {
        await refreshRescueBoard();
        onMissionChanged();
      }
    } catch (actionError) {
      setError(errorText(actionError));
    } finally {
      busyRef.current = false;
      setBusyId(null);
    }
  }

  async function acceptNpcRescue(mission: NpcRescueMission) {
    busyRef.current = true;
    setBusyId("npc-rescue:" + mission.id);
    setError(null);
    setNotice(null);
    try {
      const { error: actionError } = await supabase.rpc("accept_planetary_npc_rescue_mission", {
        p_mission_id: mission.id,
      });
      if (actionError) {
        setError(errorText(actionError));
        if (isAuthOrRateLimitError(actionError)) authBlocked.current = true;
      } else {
        setNotice("Misión de rescate aceptada: " + mission.ship_name + ".");
        await loadBoard(true);
        await refreshRescueBoard();
        onMissionChanged();
      }
    } catch (actionError) {
      setError(errorText(actionError));
    } finally {
      busyRef.current = false;
      setBusyId(null);
    }
  }

  async function dockNpcRescue(mission: NpcRescueMission) {
    busyRef.current = true;
    setBusyId("npc-rescue:" + mission.id);
    setError(null);
    setNotice(null);
    try {
      const { error: actionError } = await supabase.rpc("dock_planetary_npc_rescue_mission", {
        p_mission_id: mission.id,
      });
      if (actionError) {
        setError(errorText(actionError));
        if (isAuthOrRateLimitError(actionError)) authBlocked.current = true;
      } else {
        await loadBoard(true);
        await refreshRescueBoard();
        onMissionChanged();
      }
    } catch (actionError) {
      setError(errorText(actionError));
    } finally {
      busyRef.current = false;
      setBusyId(null);
    }
  }

  async function returnNpcRescue(mission: NpcRescueMission) {
    busyRef.current = true;
    setBusyId("npc-rescue:" + mission.id);
    setError(null);
    setNotice(null);
    try {
      const { error: actionError } = await supabase.rpc("start_planetary_npc_rescue_return", {
        p_mission_id: mission.id,
      });
      if (actionError) {
        setError(errorText(actionError));
        if (isAuthOrRateLimitError(actionError)) authBlocked.current = true;
      } else {
        await loadBoard(true);
        await refreshRescueBoard();
        onMissionChanged();
      }
    } catch (actionError) {
      setError(errorText(actionError));
    } finally {
      busyRef.current = false;
      setBusyId(null);
    }
  }

  async function rejectRescue(mission: RescueMission) {
    busyRef.current = true;
    setBusyId("rescue:" + mission.id);
    setError(null);
    setNotice(null);
    try {
      const { error: actionError } = await supabase.rpc("reject_ship_rescue_mission", {
        p_mission_id: mission.id,
      });
      if (actionError) {
        setError(errorText(actionError));
        if (isAuthOrRateLimitError(actionError)) authBlocked.current = true;
      } else {
        setNotice("Señal descartada.");
        await refreshRescueBoard();
      }
    } catch (actionError) {
      setError(errorText(actionError));
    } finally {
      busyRef.current = false;
      setBusyId(null);
    }
  }

  async function cancel(mission: Mission) {
    busyRef.current = true;
    setBusyId(mission.id);
    setError(null);
    setNotice(null);
    const { error: actionError } = await supabase.rpc("cancel_planetary_demand_mission", {
      p_mission_id: mission.id,
    });
    if (actionError) {
      setError(errorText(actionError.message));
    } else {
      setNotice("Contrato cancelado. Se ha descontado el 20 % de la recompensa.");
      setConfirmCancelId(null);
      await loadBoard(true);
      onMissionChanged();
    }
    busyRef.current = false;
    setBusyId(null);
  }

  if (loading && !board) {
    return (
      <section className="missions-panel missions-panel--loading">
        <header className="missions-panel__top">
          <div className="missions-panel__title">
            <ClipboardList size={17} />
            <div><h1>Misiones</h1></div>
          </div>
        </header>
        <ModuleLoadingState message="Consultando tablón de misiones…" />
      </section>
    );
  }

  if (!board) {
    return (
      <section className="missions-panel missions-panel--empty">
        <ClipboardList size={22} />
        <h1>Misiones</h1>
        {error ? <p className="missions-panel__error" role="alert">{error}</p> : null}
        <button type="button" className="missions-panel__retry" onClick={() => { authBlocked.current = false; void loadBoard(); }}>
          <RefreshCw size={13} /> Reintentar
        </button>
      </section>
    );
  }

  const canAccept = board.is_at_jump_port
    && board.active_missions_count < board.active_mission_limit
    && busyId === null;
  return (
    <section className="missions-panel">
      <div className="missions-panel__top">
        <ModuleHeader
          title={missionView === "lore" ? "Misiones de lore" : "Misiones opcionales"}
          titleIcon={missionView === "lore" ? ClipboardPenLine : ClipboardClock}
          planetName={planetName}
          systemCoordinate={systemCoordinate}
          actionIcon={missionView === "lore" ? ClipboardClock : ClipboardPenLine}
          actionLabel={missionView === "lore" ? "Abrir misiones opcionales" : "Volver a misiones de lore"}
          actionTitle={missionView === "lore" ? "Opcionales" : "Lore"}
          actionPressed={missionView === "scheduled"}
          onAction={() => {
            setMissionView((currentView) => currentView === "lore" ? "scheduled" : "lore");
            setError(null);
            setNotice(null);
            setConfirmCancelId(null);
          }}
        />
      </div>

      {error ? <p className="missions-panel__error" role="alert">{error}</p> : null}
      {notice ? <p className="missions-panel__notice" role="status">{notice}</p> : null}
      {(board.available_rescue_missions.length > 0 || board.active_rescue_missions.length > 0) ? (
        <section className="missions-panel__rescue-dock" aria-label="Señales de auxilio">
          {board.available_rescue_missions.length > 0 ? (
            <section className="missions-panel__section missions-panel__section--rescue">
              <div className="missions-panel__section-heading">
                <h2>Señales de auxilio</h2>
                <span>{board.available_rescue_missions.length}</span>
              </div>
              {board.available_rescue_missions.map((mission) => (
                <RescueMissionCard
                  key={mission.id}
                  mission={mission}
                  now={now}
                  accepted={false}
                  busy={busyId === "rescue:" + mission.id}
                  onAccept={(selectedMission) => void acceptRescue(selectedMission)}
                  onReject={(selectedMission) => void rejectRescue(selectedMission)}
                />
              ))}
            </section>
          ) : null}
          {board.active_rescue_missions.length > 0 ? (
            <section className="missions-panel__section missions-panel__section--rescue">
              <div className="missions-panel__section-heading">
                <h2>Rescates en tu registro</h2>
                <span>{board.active_rescue_missions.length}</span>
              </div>
              {board.active_rescue_missions.map((mission) => (
                <RescueMissionCard
                  key={mission.id}
                  mission={mission}
                  now={now}
                  accepted
                  busy={busyId === "rescue:" + mission.id}
                  onDock={(selectedMission) => void dockRescue(selectedMission)}
                  onReturn={(selectedMission) => void returnRescue(selectedMission)}
                />
              ))}
            </section>
          ) : null}
        </section>
      ) : null}
      <div className="missions-panel__list">
        {missionView === "lore" ? (
          <section className="missions-panel__section missions-panel__lore-empty" aria-label="Misiones de lore" />
        ) : (
          <>
        {board.active_missions.length > 0 ? (
          <section className="missions-panel__section">
            <h2>Contratos activos</h2>
            {board.active_missions.map((mission) => {
              const progress = Math.min(100, mission.delivered_quantity / mission.quantity * 100);
              const fee = Math.ceil(mission.reward_credits * 0.20);
              const busy = busyId === mission.id;
              return (
                <article className="mission-card mission-card--active" key={mission.id}>
                  <div className="mission-card__heading">
                    <div className="mission-card__identity">
                      <h3>{mission.mission_name}</h3>
                      <span>{mission.good_name} · {mission.delivered_quantity.toLocaleString("es-ES")} / {mission.quantity.toLocaleString("es-ES")} {missionQuantityUnit(mission.quantity_unit, mission.quantity)}</span>
                    </div>
                    <strong className="mission-card__reward"><CreditAmount value={mission.reward_credits} iconSize={9} /></strong>
                  </div>
                  <div className="mission-card__progress" role="progressbar"
                    aria-valuemin={0} aria-valuemax={mission.quantity}
                    aria-valuenow={mission.delivered_quantity}
                    aria-label={"Entrega de " + mission.mission_name}>
                    <span style={{ width: progress + "%" }} />
                  </div>
                  <p className="mission-card__destination">
                    <MapPin size={12} /> {mission.destination_name} · {coordinate(mission.system_x, mission.system_y, mission.system_z)}
                  </p>
                  <details className="mission-card__description">
                    <summary>Descripción</summary>
                    <p>{mission.description}</p>
                  </details>
                  {confirmCancelId === mission.id ? (
                    <div className="mission-card__confirm">
                      <span>Cancelar cuesta <CreditAmount value={fee} iconSize={9} /> (20 %).</span>
                      <div>
                        <button type="button" disabled={busy} onClick={() => void cancel(mission)}>
                          {busy ? "Cancelando…" : "Confirmar"}
                        </button>
                        <button type="button" className="is-secondary" disabled={busy}
                          onClick={() => setConfirmCancelId(null)}>Volver</button>
                      </div>
                    </div>
                  ) : (
                    <button type="button" className="mission-card__cancel"
                      disabled={busyId !== null}
                      onClick={() => setConfirmCancelId(mission.id)}>
                      <Ban size={12} /> Cancelar contrato
                    </button>
                  )}
                </article>
              );
            })}
          </section>
        ) : null}

        {board.active_npc_rescue_missions.length > 0 ? (
          <section className="missions-panel__section missions-panel__section--rescue">
            <div className="missions-panel__section-heading">
              <h2>Rescates NPC en curso</h2>
              <span>{board.active_npc_rescue_missions.length}</span>
            </div>
            {board.active_npc_rescue_missions.map((mission) => (
              <NpcRescueMissionCard
                key={mission.id}
                mission={mission}
                accepted
                canAccept={false}
                busy={busyId === "npc-rescue:" + mission.id}
                onDock={(selectedMission) => void dockNpcRescue(selectedMission)}
                onReturn={(selectedMission) => void returnNpcRescue(selectedMission)}
              />
            ))}
          </section>
        ) : null}

        {board.available_npc_rescue_missions.length > 0 ? (
          <section className="missions-panel__section missions-panel__section--rescue">
            <div className="missions-panel__section-heading">
              <h2>Rescates disponibles</h2>
              <span>{board.available_npc_rescue_missions.length}</span>
            </div>
            {board.available_npc_rescue_missions.map((mission) => (
              <NpcRescueMissionCard
                key={mission.id}
                mission={mission}
                accepted={false}
                canAccept={canAccept}
                busy={busyId === "npc-rescue:" + mission.id}
                onAccept={(selectedMission) => void acceptNpcRescue(selectedMission)}
              />
            ))}
          </section>
        ) : null}

        {!board.is_at_jump_port ? (
          <p className="missions-panel__locked">El tablón se consulta en el puerto de salto.</p>
        ) : null}
        {board.available_missions.length > 0 ? (
          <section className="missions-panel__section">
            <div className="missions-panel__section-heading">
              <h2>Disponibles</h2>
              <span>{board.available_missions.length}</span>
            </div>
            {board.is_at_jump_port ? board.available_missions.map((mission) => (
              <article className="mission-card" key={mission.id}>
                <div className="mission-card__heading">
                  <div className="mission-card__identity">
                    <h3>{mission.mission_name}</h3>
                    <span><Package size={12} /> {mission.quantity.toLocaleString("es-ES")} {missionQuantityUnit(mission.quantity_unit, mission.quantity)} × {mission.good_name}</span>
                  </div>
                  <strong className="mission-card__reward"><CreditAmount value={mission.reward_credits} iconSize={9} /></strong>
                </div>
                <p className="mission-card__destination">
                  <MapPin size={12} /> {mission.destination_name} · {coordinate(mission.system_x, mission.system_y, mission.system_z)}
                </p>
                <details className="mission-card__description">
                  <summary>Descripción</summary>
                  <p>{mission.description}</p>
                </details>
                <button type="button" className="mission-card__accept" disabled={!canAccept}
                  onClick={() => void accept(mission)}>
                  {busyId === mission.id ? "Aceptando…" : <><Check size={13} /> Aceptar misión</>}
                </button>
              </article>
            )) : null}
          </section>
        ) : null}


          </>
        )}
      </div>
    </section>
  );
}
