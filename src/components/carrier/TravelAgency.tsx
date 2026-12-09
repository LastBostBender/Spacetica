import { useEffect, useState } from "react";
import {
  ArrowRight,
  Armchair,
  Check,
  ChevronDown,
  ChevronUp,
  Clock3,
  LoaderCircle,
  MapPin,
  Plane,
  Ship,
  Ticket,
  Users,
} from "lucide-react";
import { supabase } from "../../lib/supabase";
import type {
  Database,
  InterstellarCarrierReservation,
  Ship as PlayerShip,
  System,
} from "../../types/database";

type AgencyRoute = Database["public"]["Functions"]["get_interstellar_carrier_agency"]["Returns"][number];

type TravelAgencyProps = {
  ship: PlayerShip;
  system: System;
  now: number;
  isAtJumpPort: boolean;
  isDockedAtPlanet: boolean;
  startingPortTravel: boolean;
  onTravelToPort: () => void;
  onShipUpdated: () => void;
};

function formatAxisCoordinate(value: number): string {
  if (value === 0) return "A";
  return `${value < 0 ? "-" : ""}${String.fromCharCode(65 + Math.abs(value))}`;
}

function formatSystemCoordinate(x: number, y: number, z: number): string {
  return [x, y, z].map(formatAxisCoordinate).join(", ");
}

function formatCredits(value: number): string {
  return new Intl.NumberFormat("es-ES", { maximumFractionDigits: 0 }).format(value);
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

function formatTime(value: string): string {
  return new Date(value).toLocaleTimeString("es-ES", {
    hour: "2-digit",
    minute: "2-digit",
  });
}

function reservationErrorMessage(message: string): string {
  if (message.includes("INSUFFICIENT_CREDITS")) return "Créditos insuficientes.";
  if (message.includes("ACTIVE_INTERSTELLAR_RESERVATION_EXISTS")) return "Ya tienes una reserva activa.";
  if (message.includes("SHIP_IN_INTERSTELLAR_WALKUP_QUEUE")) return "Tu nave está en una cola de última llamada.";
  if (message.includes("RESERVATIONS_ONLY_DURING_LOADING") || message.includes("RESERVATION_WINDOW_CLOSED")) return "La ventana de reserva ha cerrado.";
  if (message.includes("INTERSTELLAR_CARRIER_NO_RESERVED_SEATS_AVAILABLE")) return "No quedan plazas reservables.";
  if (message.includes("SHIP_MUST_BE_DOCKED_AT_A_PLANET")) return "Acopla la nave a un planeta antes de reservar.";
  if (message.includes("SHIP_NOT_IN_CARRIER_DEPARTURE_SYSTEM")) return "La nave ya no está en el sistema de origen.";
  if (message.includes("CARRIER_TICKET_ALREADY_USED")) return "El billete ya fue utilizado.";
  return "No se pudo completar la operación.";
}

function RouteTicket({
  route,
  originCoordinate,
  now,
  ship,
  activeReservation,
  expanded,
  busy,
  onToggle,
  onBuy,
  onCancel,
  actionError,
}: {
  route: AgencyRoute;
  originCoordinate: string;
  now: number;
  ship: PlayerShip;
  activeReservation: InterstellarCarrierReservation | null;
  expanded: boolean;
  busy: boolean;
  onToggle: () => void;
  onBuy: () => void;
  onCancel: () => void;
  actionError: string | null;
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
  const reservationWindowOpen = route.is_current_port
    && route.phase === "loading"
    && now < reservationCutoffMs;
  const seatsAvailable = route.available_seats > 0;
  const canBuy = reservationWindowOpen
    && seatsAvailable
    && !activeReservation
    && ship.credits >= route.fare_credits;
  const ownsThisTicket = activeReservation?.carrier_id === route.carrier_id;
  const canCancel = ownsThisTicket && activeReservation?.status === "reserved";
  const phaseAtPlayerPort = route.is_current_port && route.phase !== "in_transit";
  const statusLabel = phaseAtPlayerPort
    ? route.phase === "last_call" ? "Última llamada" : "En puerto"
    : route.phase === "in_transit" ? "En salto" : `En puerto · ${route.phase_system_name}`;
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
          <strong>{formatCredits(route.fare_credits)}</strong>
          <small>Crd.</small>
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
              <small>{formatTime(route.next_departure_at)}</small>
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
          ) : (
            <div className="travel-ticket__purchase">
              <button
                type="button"
                className="travel-ticket__buy"
                disabled={!canBuy || busy}
                onClick={onBuy}
              >
                {busy ? <LoaderCircle className="travel-ticket__spin" size={14} /> : <Ticket size={14} />}
                Comprar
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
}: TravelAgencyProps) {
  const [view, setView] = useState<"reservations" | "passengers">("reservations");
  const [routes, setRoutes] = useState<AgencyRoute[]>([]);
  const [activeReservation, setActiveReservation] = useState<InterstellarCarrierReservation | null>(null);
  const [loading, setLoading] = useState(true);
  const [expandedRouteId, setExpandedRouteId] = useState<string | null>(null);
  const [busyRouteId, setBusyRouteId] = useState<string | null>(null);
  const [actionError, setActionError] = useState<string | null>(null);

  const isOnboard = activeReservation?.status === "boarded"
    || activeReservation?.status === "in_transit";
  const atPort = isAtJumpPort && isDockedAtPlanet && !isOnboard;

  useEffect(() => {
    if (!atPort && view === "passengers") setView("reservations");
  }, [atPort, view]);

  useEffect(() => {
    let active = true;
    let syncing = false;

    async function syncAgency() {
      if (syncing || !active) return;
      syncing = true;

      const { data: sessionResult } = await supabase.auth.getSession();
      if (!sessionResult.session) {
        if (active) setLoading(false);
        syncing = false;
        return;
      }

      const [routeResult, reservationResult] = await Promise.all([
        supabase.rpc("get_interstellar_carrier_agency"),
        supabase
          .from("interstellar_carrier_reservations")
          .select("*")
          .eq("ship_id", ship.id)
          .in("status", ["reserved", "boarded", "in_transit"])
          .maybeSingle(),
      ]);

      if (active) {
        if (!routeResult.error) setRoutes(routeResult.data ?? []);
        if (!reservationResult.error) setActiveReservation(reservationResult.data);
        setLoading(false);
      }

      syncing = false;
    }

    void syncAgency();
    const timer = window.setInterval(() => { void syncAgency(); }, 5000);

    return () => {
      active = false;
      window.clearInterval(timer);
    };
  }, [ship.id]);

  async function handleBuy(route: AgencyRoute) {
    setBusyRouteId(route.carrier_id);
    setActionError(null);

    const { data, error } = await supabase.rpc("reserve_interstellar_carrier", {
      p_carrier_id: route.carrier_id,
    });

    if (error) {
      setActionError(reservationErrorMessage(error.message));
      setBusyRouteId(null);
      return;
    }

    if (data) setActiveReservation(data);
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
      setActionError(reservationErrorMessage(error.message));
      setBusyRouteId(null);
      return;
    }

    setActiveReservation(data?.status === "cancelled" || data?.status === "expired" ? null : data);
    setBusyRouteId(null);
    onShipUpdated();
  }

  const currentCoordinate = formatSystemCoordinate(system.x, system.y, system.z);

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
          disabled={!atPort}
          onClick={() => setView((current) => current === "reservations" ? "passengers" : "reservations")}
          aria-label={view === "reservations" ? "Mostrar pasajeros" : "Mostrar reservas"}
          title={atPort ? (view === "reservations" ? "Pasajeros" : "Reservas") : "Disponible en el planeta-puerto"}
        >
          {view === "reservations" ? <Users size={16} /> : <Ticket size={16} />}
          <span>{view === "reservations" ? "Pasajeros" : "Reservas"}</span>
        </button>
      </header>

      {view === "passengers" ? (
        <div className="travel-agency__passengers"><Users size={22} /></div>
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
                ship={ship}
                activeReservation={activeReservation}
                expanded={expandedRouteId === route.carrier_id}
                busy={busyRouteId === route.carrier_id}
                onToggle={() => setExpandedRouteId((current) => (
                  current === route.carrier_id ? null : route.carrier_id
                ))}
                onBuy={() => { void handleBuy(route); }}
                onCancel={() => { void handleCancel(); }}
                actionError={expandedRouteId === route.carrier_id ? actionError : null}
              />
            ))}
          </div>

          {!isAtJumpPort ? (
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
