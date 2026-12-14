import { useCallback, useEffect, useState } from "react";
import {
  ArrowRight,
  Armchair,
  Check,
  ChevronDown,
  CircleStar,
  ChevronUp,
  Clock3,
  LoaderCircle,
  MapPin,
  Plane,
  Ship,
  Ticket,
  Users,
  PlaneLanding,
  PlaneTakeoff,
  X,
} from "lucide-react";
import { supabase } from "../../lib/supabase";
import type {
  Database,
  InterstellarCarrierReservation,
  Ship as PlayerShip,
  System,
} from "../../types/database";

type AgencyRoute = Database["public"]["Functions"]["get_interstellar_carrier_agency"]["Returns"][number];
type CarrierManifestSlot = Database["public"]["Functions"]["get_interstellar_carrier_manifest"]["Returns"][number];

type CarrierPortSignal = {
  carrier_id: string;
  origin_port_planet_name: string;
  phase: string;
  phase_started_at: string;
};

type TravelAgencyProps = {
  ship: PlayerShip;
  system: System;
  now: number;
  isAtJumpPort: boolean;
  isDockedAtPlanet: boolean;
  startingPortTravel: boolean;
  onTravelToPort: () => void;
  onShipUpdated: () => void;
  activeReservation: InterstellarCarrierReservation | null;
  onReservationChange: (reservation: InterstellarCarrierReservation | null) => void;
  portSignals: CarrierPortSignal[];
  onDismissPortSignals: (keys: string[]) => void;
};

function formatAxisCoordinate(value: number): string {
  if (value === 0) return "A";
  return `${value < 0 ? "-" : ""}${String.fromCharCode(65 + Math.abs(value))}`;
}

function formatSystemCoordinate(x: number, y: number, z: number): string {
  return [x, y, z].map(formatAxisCoordinate).join(", ");
}

function formatCredits(value: number): string {
  return new Intl.NumberFormat("es-ES", { maximumFractionDigits: 0 })
    .format(value)
    .replace(/[.\u00A0\u202F]/g, " ");
}

type CarrierBlockingDebt = {
  id: string;
  system_x: number;
  system_y: number;
  system_z: number;
  total_outstanding_credits: number;
};

type CarrierBankOverview = {
  ship_credits: number;
  loans: CarrierBlockingDebt[];
};

type DebtCheckState = "loading" | "ready" | "error";

function CreditAmount({ value, iconSize = 8 }: { value: number; iconSize?: number }) {
  const formatted = formatCredits(value);
  return (
    <span className="finance-credit-amount" role="img" aria-label={formatted + " créditos"}>
      {formatted}
      <CircleStar size={iconSize} strokeWidth={1.8} aria-hidden="true" />
    </span>
  );
}

function formatDuration(seconds: number): string {
  const total = Math.max(0, Math.ceil(seconds));
  const hours = Math.floor(total / 3600);
  const minutes = Math.floor((total % 3600) / 60);
  const remainingSeconds = total % 60;

  if (hours > 0) return `${hours} h ${minutes.toString().padStart(2, "0")} min`;
  if (minutes > 0) return `${minutes} min ${remainingSeconds.toString().padStart(2, "0")} s`;
  return `${remainingSeconds} s`;
}

type CarrierActionError = {
  message?: string;
  details?: string | null;
  hint?: string | null;
  code?: string;
};

function reservationErrorMessage(error: CarrierActionError): string {
  // PostgREST can place a PostgreSQL exception identifier in message or details.
  const diagnostic = [error.code, error.message, error.details, error.hint]
    .filter((part): part is string => typeof part === "string" && part.length > 0)
    .join(" ")
    .toUpperCase();

  if (diagnostic.includes("BANK_ACTIVE_DEBT_BLOCKS_INTERSTELLAR_TRAVEL")) {
    return "No puedes reservar el salto mientras tengas una deuda bancaria activa en este sistema. Amortiza el préstamo pendiente y vuelve a intentarlo.";
  }
  if (diagnostic.includes("INSUFFICIENT_CREDITS")) return "No tienes créditos suficientes para completar esta operación.";
  if (diagnostic.includes("BANK_LOAN_NOT_FOUND")) return "La deuda ya no está activa. Se actualizará el ticket.";
  if (diagnostic.includes("REPAYMENT_EXCEEDS_DEBT")) return "El saldo de la deuda cambió. Actualiza el ticket e inténtalo de nuevo.";
  if (diagnostic.includes("SHIP_MUST_BE_IN_CARRIER_ORIGIN_SYSTEM")) return "Tu nave debe estar en el sistema solar de origen del porta-naves.";
  if (diagnostic.includes("ACTIVE_INTERSTELLAR_RESERVATION_EXISTS")) return "Ya tienes una reserva activa.";
  if (diagnostic.includes("SHIP_IN_INTERSTELLAR_WALKUP_QUEUE")) return "Tu nave está en una cola de última llamada.";
  if (diagnostic.includes("RESERVATIONS_ONLY_DURING_LOADING") || diagnostic.includes("RESERVATION_WINDOW_CLOSED")) return "La ventana de reserva ha cerrado.";
  if (diagnostic.includes("INTERSTELLAR_CARRIER_NO_RESERVED_SEATS_AVAILABLE")) return "No quedan plazas reservables para esta salida.";
  if (diagnostic.includes("SHIP_MUST_BE_DOCKED_AT_A_PLANET")) return "No puedes reservar mientras tu nave esté embarcada en otro porta-naves.";
  if (diagnostic.includes("SHIP_NOT_IN_CARRIER_DEPARTURE_SYSTEM")) return "Tu nave ya no está en el sistema de origen.";
  if (diagnostic.includes("CARRIER_TICKET_ALREADY_USED")) return "Este billete ya fue utilizado.";
  if (diagnostic.includes("DISEMBARK_LOCKED_WITHIN_FINAL_FIVE_MINUTES")) return "El desembarque se cierra durante los últimos cinco minutos antes de la salida.";
  if (diagnostic.includes("CARRIER_HAS_DEPARTED")) return "El porta-naves ya ha partido.";
  if (diagnostic.includes("PLAYER_IS_NOT_ONBOARD")) return "Tu nave ya no está a bordo.";
  if (diagnostic.includes("CARRIER_ALREADY_FULL_AND_DEPARTING")) return "El porta-naves está completo y va a partir.";

  // Distinguish an actual transport/server failure from a known game-rule rejection.
  if (diagnostic.includes("FETCH") || diagnostic.includes("NETWORK") || diagnostic.includes("TIMEOUT") ||
      diagnostic.includes("PGRST") || diagnostic.includes("5XX") || diagnostic.includes("INTERNAL SERVER ERROR")) {
    return "No se pudo conectar con la agencia del porta-naves. La operación no se ha confirmado; actualiza la agencia antes de volver a intentarlo.";
  }
  return "La agencia rechazó la operación por una condición no identificada. No se ha confirmado la compra; actualiza la agencia y vuelve a intentarlo.";
}

function RouteTicket({
  route,
  originCoordinate,
  now,
  activeReservation,
  expanded,
  busy,
  onToggle,
  onBuy,
  onCancel,
  actionError,
  blockingDebt,
  debtCheck,
  shipCredits,
  onPayDebt,
}: {
  route: AgencyRoute;
  originCoordinate: string;
  now: number;
  activeReservation: InterstellarCarrierReservation | null;
  expanded: boolean;
  busy: boolean;
  onToggle: () => void;
  onBuy: () => void;
  onCancel: () => void;
  actionError: string | null;
  blockingDebt: CarrierBlockingDebt | null;
  debtCheck: DebtCheckState;
  shipCredits: number;
  onPayDebt: () => void;
}) {
  const destinationCoordinate = formatSystemCoordinate(
    route.destination_x,
    route.destination_y,
    route.destination_z,
  );
  const departureMs = Date.parse(route.next_departure_at);
  const departureSeconds = Number.isFinite(departureMs) ? (departureMs - now) / 1000 : 0;
  const reservationCutoffMs = route.reservation_closes_at
    ? Date.parse(route.reservation_closes_at)
    : Number.POSITIVE_INFINITY;
  const reservationWindowOpen = Number.isFinite(reservationCutoffMs)
    && now < reservationCutoffMs;
  const seatsAvailable = route.available_seats > 0;
  const canBuy = debtCheck === "ready"
    && !blockingDebt
    && reservationWindowOpen
    && seatsAvailable
    && !activeReservation
    && shipCredits >= route.fare_credits;
  const ownsThisTicket = activeReservation?.carrier_id === route.carrier_id;
  const canCancel = ownsThisTicket && activeReservation?.status === "reserved";
  const phaseAtPlayerPort = route.is_current_port
    && (route.phase === "loading" || route.phase === "last_call");
  const canPayDebt = debtCheck === "ready"
    && blockingDebt !== null
    && phaseAtPlayerPort
    && shipCredits >= blockingDebt.total_outstanding_credits;
  const phasePortPlanetName = route.is_current_port
    ? route.origin_port_planet_name
    : route.destination_port_planet_name;
  const phasePortCoordinate = route.is_current_port ? originCoordinate : destinationCoordinate;
  const statusLabel = route.availability_is_next_cycle
    ? "Próxima carga"
    : phaseAtPlayerPort
      ? route.phase === "last_call" ? "Última llamada" : "En puerto"
      : route.phase === "in_transit"
        ? "En salto"
        : `En puerto · ${phasePortPlanetName} [${phasePortCoordinate}]`;
  const StatusIcon = route.phase === "in_transit" ? Ship : MapPin;
  const seatLabel = route.availability_is_next_cycle
    ? `${route.seat_capacity} · próxima carga`
    : `${route.available_seats} / ${route.seat_capacity}`;

  return (
    <article className={`travel-ticket${expanded ? " is-expanded" : ""}`}>
      <button
        type="button"
        className="travel-ticket__summary"
        aria-expanded={expanded}
        onClick={onToggle}
      >
        <span className="travel-ticket__route">
          <span>
            <small>[{originCoordinate}]</small>
            <strong>{route.origin_port_planet_name}</strong>
          </span>
          <ArrowRight size={15} strokeWidth={1.7} aria-hidden="true" />
          <span>
            <small>[{destinationCoordinate}]</small>
            <strong>{route.destination_port_planet_name}</strong>
          </span>
        </span>
        <span className="travel-ticket__perforation" />
        <span className="travel-ticket__fare">
          <CreditAmount value={route.fare_credits} iconSize={11} />
          {expanded ? <ChevronUp size={15} /> : <ChevronDown size={15} />}
        </span>
      </button>

      {expanded ? (
        <div className="travel-ticket__details">
          <div className="travel-ticket__detail">
            <span>Estado</span>
            <strong>
              <StatusIcon size={14} strokeWidth={1.8} />
              {ownsThisTicket && activeReservation?.status === "in_transit"
                ? "En salto"
                : ownsThisTicket && activeReservation?.status === "boarded"
                  ? "En puerto"
                  : statusLabel}
            </strong>
          </div>
          <div className="travel-ticket__metrics">
            <div>
              <span><Clock3 size={12} /> Próxima salida</span>
              <strong>{formatDuration(departureSeconds)}</strong>
            </div>
            <div>
              <span><Armchair size={12} /> Plazas disponibles</span>
              <strong>{seatLabel}</strong>
            </div>
          </div>

          {ownsThisTicket ? (
            <div className="travel-ticket__booking">
              <span><Check size={13} /> Reserva confirmada</span>
              {canCancel ? (
                <button
                  type="button"
                  className="travel-ticket__cancel"
                  disabled={busy}
                  onClick={onCancel}
                >
                  {busy ? <LoaderCircle className="travel-ticket__spin" size={14} /> : null}
                  Cancelar reserva
                </button>
              ) : (
                <span className="travel-ticket__used">Billete utilizado</span>
              )}
            </div>
          ) : blockingDebt ? (
            <div className="travel-ticket__purchase travel-ticket__debt-payment">
              <button
                type="button"
                className="travel-ticket__buy"
                disabled={!canPayDebt || busy}
                onClick={onPayDebt}
              >
                {busy ? <LoaderCircle className="travel-ticket__spin" size={14} /> : <CircleStar size={14} />}
                {busy ? "Procesando…" : <>Pagar deuda <CreditAmount value={blockingDebt.total_outstanding_credits} iconSize={9} /></>}
              </button>
              {!phaseAtPlayerPort ? (
                <small className="travel-ticket__payment-note">
                  Disponible cuando el porta-naves esté en el planeta-puerto de este sistema.
                </small>
              ) : shipCredits < blockingDebt.total_outstanding_credits ? (
                <small className="travel-ticket__payment-note">
                  Créditos disponibles: <CreditAmount value={shipCredits} iconSize={8} />
                </small>
              ) : null}
              {actionError ? <span role="alert">{actionError}</span> : null}
            </div>
          ) : debtCheck !== "ready" ? (
            <div className="travel-ticket__purchase">
              <button type="button" className="travel-ticket__buy" disabled>
                <LoaderCircle className="travel-ticket__spin" size={14} />
                {debtCheck === "loading" ? "Verificando deuda…" : "Deuda no verificada"}
              </button>
              {debtCheck === "error" ? (
                <span role="alert">No se pudo comprobar la deuda del sistema. Actualiza la agencia.</span>
              ) : null}
            </div>
          ) : (
            <div className="travel-ticket__purchase">
              <button
                type="button"
                className="travel-ticket__buy"
                disabled={!canBuy || busy}
                onClick={onBuy}
              >
                {busy ? <LoaderCircle className="travel-ticket__spin" size={14} /> : <Ticket size={14} />}
                Comprar ticket
              </button>
              {actionError ? <span role="alert">{actionError}</span> : null}
            </div>
          )}
        </div>
      ) : null}
    </article>
  );
}

export function TravelAgency({
  ship,
  system,
  now,
  isAtJumpPort,
  isDockedAtPlanet,
  startingPortTravel,
  onTravelToPort,
  onShipUpdated,
  activeReservation,
  onReservationChange,
  portSignals,
  onDismissPortSignals,
}: TravelAgencyProps) {
  const [view, setView] = useState<"reservations" | "passengers">("reservations");
  const [routes, setRoutes] = useState<AgencyRoute[]>([]);
  const [manifestSlots, setManifestSlots] = useState<CarrierManifestSlot[]>([]);
  const [manifestLoading, setManifestLoading] = useState(true);
  const [loading, setLoading] = useState(true);
  const [expandedRouteId, setExpandedRouteId] = useState<string | null>(null);
  const [busyRouteId, setBusyRouteId] = useState<string | null>(null);
  const [actionError, setActionError] = useState<string | null>(null);
  const [blockingDebt, setBlockingDebt] = useState<CarrierBlockingDebt | null>(null);
  const [shipCredits, setShipCredits] = useState(0);
  const [debtCheck, setDebtCheck] = useState<DebtCheckState>("loading");

  const isOnboard = activeReservation?.status === "boarded"
    || activeReservation?.status === "in_transit";

  const loadBlockingDebt = useCallback(async () => {
    const { data, error } = await supabase.rpc("get_bank_overview");
    if (error || !data) {
      setDebtCheck("error");
      return;
    }

    const overview = data as unknown as CarrierBankOverview;
    const debt = overview.loans?.find((loan) =>
      loan.system_x === system.x
      && loan.system_y === system.y
      && loan.system_z === system.z
      && loan.total_outstanding_credits > 0,
    ) ?? null;

    setBlockingDebt(debt);
    setShipCredits(Number(overview.ship_credits) || 0);
    setDebtCheck("ready");
  }, [system.x, system.y, system.z]);

  useEffect(() => {
    if (!isOnboard && view === "passengers") setView("reservations");
  }, [isOnboard, view]);

  useEffect(() => {
    if (activeReservation?.status === "in_transit") setView("passengers");
  }, [activeReservation?.status]);

  useEffect(() => {
    let active = true;
    let syncing = false;
    let syncPending = false;
    let lastCarrierChangeKey = "";

    async function syncAgency() {
      if (!active || document.visibilityState !== "visible") return;
      if (syncing) {
        syncPending = true;
        return;
      }
      syncing = true;

      try {
        const { data: sessionResult } = await supabase.auth.getSession();
        if (!active) return;
        if (!sessionResult.session) {
          setLoading(false);
          setManifestLoading(false);
          return;
        }

        const [routeResult] = await Promise.all([
          supabase.rpc("get_interstellar_carrier_agency"),
          loadBlockingDebt(),
        ]);
        const isOnboardNow = activeReservation?.status === "boarded"
          || activeReservation?.status === "in_transit";
        let nextManifest: CarrierManifestSlot[] | null = [];

        if (isOnboardNow) {
          const { data, error } = await supabase.rpc("get_interstellar_carrier_manifest");
          nextManifest = error ? null : data ?? [];
        }

        if (active) {
          if (!routeResult.error) setRoutes(routeResult.data ?? []);
          if (nextManifest !== null) setManifestSlots(nextManifest);
          setLoading(false);
          setManifestLoading(false);
        }
      } finally {
        syncing = false;
        if (syncPending && active && document.visibilityState === "visible") {
          syncPending = false;
          void syncAgency();
        }
      }
    }

    function handleCarrierChange(payload: { new: unknown }) {
      const carrier = payload.new as {
        id: string;
        a_x: number;
        a_y: number;
        a_z: number;
        b_x: number;
        b_y: number;
        b_z: number;
        phase: string;
        phase_started_at: string;
        passenger_count: number;
        reservation_revision: number;
      };

      const adjacent = Math.abs(carrier.a_x - carrier.b_x)
        + Math.abs(carrier.a_y - carrier.b_y)
        + Math.abs(carrier.a_z - carrier.b_z) === 1;
      const touchesCurrentSystem = (
        carrier.a_x === system.x
        && carrier.a_y === system.y
        && carrier.a_z === system.z
      ) || (
        carrier.b_x === system.x
        && carrier.b_y === system.y
        && carrier.b_z === system.z
      );

      if (!adjacent || !touchesCurrentSystem) return;

      const changeKey = [
        carrier.id,
        carrier.phase,
        carrier.phase_started_at,
        carrier.passenger_count,
        carrier.reservation_revision,
      ].join(":");
      if (changeKey === lastCarrierChangeKey) return;
      lastCarrierChangeKey = changeKey;
      void syncAgency();
    }

    const channel = supabase
      .channel("carrier-agency:" + system.x + ":" + system.y + ":" + system.z)
      .on(
        "postgres_changes",
        {
          event: "UPDATE",
          schema: "public",
          table: "interstellar_carriers",
          filter: "a_x=eq." + system.x,
        },
        handleCarrierChange,
      )
      .on(
        "postgres_changes",
        {
          event: "UPDATE",
          schema: "public",
          table: "interstellar_carriers",
          filter: "b_x=eq." + system.x,
        },
        handleCarrierChange,
      )
      .subscribe((status) => {
        if (status === "SUBSCRIBED" && active) void syncAgency();
      });

    const onVisibilityChange = () => {
      if (document.visibilityState === "visible") void syncAgency();
    };
    document.addEventListener("visibilitychange", onVisibilityChange);
    void syncAgency();

    return () => {
      active = false;
      document.removeEventListener("visibilitychange", onVisibilityChange);
      void supabase.removeChannel(channel);
    };
  }, [
    ship.id,
    system.x,
    system.y,
    system.z,
    loadBlockingDebt,
    activeReservation?.status,
    activeReservation?.carrier_id,
  ]);

  async function handleBuy(route: AgencyRoute) {
    setBusyRouteId(route.carrier_id);
    setActionError(null);

    const { data, error } = await supabase.rpc("reserve_interstellar_carrier", {
      p_carrier_id: route.carrier_id,
    });

    if (error) {
      setActionError(reservationErrorMessage(error));
      setBusyRouteId(null);
      return;
    }

    if (data) onReservationChange(data);
    setBusyRouteId(null);
    onShipUpdated();
  }

  async function handlePayDebt(route: AgencyRoute) {
    if (!blockingDebt || debtCheck !== "ready") return;

    setBusyRouteId(route.carrier_id);
    setActionError(null);

    const { error } = await supabase.rpc("repay_bank_loan", {
      p_loan_id: blockingDebt.id,
      p_amount: blockingDebt.total_outstanding_credits,
    });

    if (error) {
      setActionError(reservationErrorMessage(error));
      await loadBlockingDebt();
      setBusyRouteId(null);
      return;
    }

    await loadBlockingDebt();
    setBusyRouteId(null);
    onShipUpdated();
  }

  async function handleCancel() {
    if (!activeReservation || activeReservation.status !== "reserved") return;

    setBusyRouteId(activeReservation.carrier_id);
    setActionError(null);

    const { data, error } = await supabase.rpc("cancel_interstellar_carrier_reservation", {
      p_reservation_id: activeReservation.id,
    });

    if (error) {
      setActionError(reservationErrorMessage(error));
      setBusyRouteId(null);
      return;
    }

    onReservationChange(data?.status === "cancelled" || data?.status === "expired" ? null : data);
    setBusyRouteId(null);
    onShipUpdated();
  }

  const currentCoordinate = formatSystemCoordinate(system.x, system.y, system.z);
  const emptyManifest = Array.from({ length: 50 }, (_, index) => ({
    seat_number: index + 1,
    ship_name: "",
    ship_class: "",
  }));
  const visibleManifest = manifestSlots.length === 50 ? manifestSlots : emptyManifest;

  return (
    <section className="travel-agency">
      <header className="travel-agency__header">
        <div className="travel-agency__identity">
          <Ticket size={20} strokeWidth={1.65} />
          <div>
            <span>{view === "reservations" ? "Porta-naves" : "Pasajeros"}</span>
            <strong>[{currentCoordinate}]</strong>
          </div>
        </div>
        <button
          type="button"
          className="travel-agency__view-toggle"
          disabled={!isOnboard}
          onClick={() => setView((current) => current === "reservations" ? "passengers" : "reservations")}
          aria-label={view === "reservations" ? "Mostrar pasajeros" : "Mostrar reservas"}
          title={isOnboard ? (view === "reservations" ? "Pasajeros" : "Reservas") : "Disponible a bordo"}
        >
          {view === "reservations" ? <Users size={16} /> : <Ticket size={16} />}
          <span>{view === "reservations" ? "Pasajeros" : "Reservas"}</span>
        </button>
      </header>

      {view === "reservations" && portSignals.length > 0 ? (
        <div className="carrier-port-notices" aria-live="polite">
          {(["loading", "last_call"] as const).map((phase) => {
            const group = portSignals.filter((signal) => signal.phase === phase);
            if (group.length === 0) return null;
            const isLastCall = phase === "last_call";
            const Icon = isLastCall ? PlaneTakeoff : PlaneLanding;
            const keys = group.map((signal) => [signal.carrier_id, signal.phase, signal.phase_started_at].join(":"));
            const locations = Array.from(new Set(group.map((signal) => signal.origin_port_planet_name)));
            return (
              <article className={`carrier-port-notice${isLastCall ? " is-last-call" : ""}`} key={phase}>
                <Icon className="carrier-port-notice__icon" size={19} strokeWidth={1.8} aria-hidden="true" />
                <div className="carrier-port-notice__copy">
                  <strong>{isLastCall ? "Última llamada" : "Porta-naves en puerto"}</strong>
                  <p>{isLastCall
                    ? `${group.length === 1 ? "Un porta-naves está a punto de partir" : `${group.length} porta-naves están a punto de partir`}${locations.length ? ` · ${locations.join(", ")}` : ""}.`
                    : `${group.length === 1 ? "Un porta-naves ha llegado a este puerto" : `${group.length} porta-naves han llegado a este puerto`}${locations.length ? ` · ${locations.join(", ")}` : ""}.`}</p>
                </div>
                <button type="button" className="carrier-port-notice__accept" onClick={() => onDismissPortSignals(keys)} aria-label="Aceptar aviso">
                  <Check size={13} aria-hidden="true" /> Aceptar
                </button>
              </article>
            );
          })}
        </div>
      ) : null}

      {view === "passengers" ? (
        <>
          <div className="travel-agency__manifest" role="grid" aria-label="Plazas del porta-naves">
            {manifestLoading ? (
              <div className="travel-agency__loading">
                <LoaderCircle className="travel-ticket__spin" size={18} />
              </div>
            ) : visibleManifest.map((slot) => {
              const occupied = !!slot.ship_name;
              const seatLabel = occupied ? slot.ship_name + " • " + slot.ship_class : "Plaza libre";
              return (
                <div
                  key={slot.seat_number}
                  className={"travel-agency__seat" + (occupied ? " is-occupied" : "")}
                  role="gridcell"
                  aria-label={seatLabel}
                  title={seatLabel}
                >
                  {occupied ? <span>{seatLabel}</span> : null}
                </div>
              );
            })}
          </div>
        </>
      ) : (
        <>
          <div className="travel-agency__tickets">
            {loading ? (
              <div className="travel-agency__loading">
                <LoaderCircle className="travel-ticket__spin" size={18} />
              </div>
            ) : routes.map((route) => (
              <RouteTicket
                key={route.carrier_id}
                route={route}
                originCoordinate={currentCoordinate}
                now={now}
                activeReservation={activeReservation}
                expanded={expandedRouteId === route.carrier_id}
                busy={busyRouteId === route.carrier_id}
                onToggle={() => setExpandedRouteId((current) => (
                  current === route.carrier_id ? null : route.carrier_id
                ))}
                onBuy={() => { void handleBuy(route); }}
                onCancel={() => { void handleCancel(); }}
                actionError={expandedRouteId === route.carrier_id ? actionError : null}
                blockingDebt={blockingDebt}
                debtCheck={debtCheck}
                shipCredits={shipCredits}
                onPayDebt={() => { void handlePayDebt(route); }}
              />
            ))}
          </div>

          {!isAtJumpPort && !isOnboard && Number(ship.fuel) > 0 ? (
            <div className="travel-agency__port-action">
              <button
                type="button"
                className="travel-agency__port-button"
                disabled={!isDockedAtPlanet || startingPortTravel}
                onClick={onTravelToPort}
                title={!isDockedAtPlanet ? "Acopla primero la nave a un planeta" : "Viajar al planeta-puerto"}
              >
                {startingPortTravel
                  ? <LoaderCircle className="travel-ticket__spin" size={15} />
                  : <Plane size={15} />}
                Viajar a planeta-puerto
              </button>
            </div>
          ) : null}
        </>
      )}
    </section>
  );
}
