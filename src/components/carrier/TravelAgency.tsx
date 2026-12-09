import { useCallback, useEffect, useState } from "react";
import {
  ArrowUpRight,
  CheckCircle2,
  Clock3,
  Compass,
  LoaderCircle,
  MapPin,
  Ticket,
  Wallet,
} from "lucide-react";
import { supabase } from "../../lib/supabase";
import type {
  Database,
  InterstellarCarrierReservation,
  Ship,
  System,
} from "../../types/database";

type AgencyRoute = Database["public"]["Functions"]["get_interstellar_carrier_agency"]["Returns"][number];

type TravelAgencyProps = {
  ship: Ship;
  system: System;
  now: number;
  canReserve: boolean;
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
  return `${new Intl.NumberFormat("es-ES", { maximumFractionDigits: 0 }).format(value)} cr`;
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

function reservationErrorMessage(message: string): string {
  if (message.includes("INSUFFICIENT_CREDITS")) return "No hay créditos suficientes para este billete.";
  if (message.includes("ACTIVE_INTERSTELLAR_RESERVATION_EXISTS")) return "Ya existe una reserva activa. Cancélala antes de elegir otra ruta.";
  if (message.includes("SHIP_IN_INTERSTELLAR_WALKUP_QUEUE")) return "Tu nave ya está en una cola de última llamada.";
  if (message.includes("RESERVATIONS_ONLY_DURING_LOADING") || message.includes("RESERVATION_WINDOW_CLOSED")) return "La ventana de reserva de esta salida ya está cerrada.";
  if (message.includes("INTERSTELLAR_CARRIER_NO_RESERVED_SEATS_AVAILABLE")) return "Se han ocupado todas las plazas reservables.";
  if (message.includes("SHIP_MUST_BE_DOCKED_AT_A_PLANET")) return "La nave debe estar acoplada a un planeta para reservar.";
  if (message.includes("SHIP_NOT_IN_CARRIER_DEPARTURE_SYSTEM")) return "La nave ya no está en el sistema de origen de esta ruta.";
  if (message.includes("CARRIER_TICKET_ALREADY_USED")) return "Este billete ya fue utilizado y no puede cancelarse.";
  return "No se pudo completar la operación. Actualiza la agencia y vuelve a intentarlo.";
}

function routePhaseLabel(route: AgencyRoute): string {
  if (route.phase === "in_transit") return "En salto";
  if (route.is_current_port) {
    return route.phase === "last_call" ? "Última llamada" : "Cargando en tu puerto";
  }
  return route.phase === "last_call"
    ? `Última llamada en ${route.phase_system_name}`
    : `Cargando en ${route.phase_system_name}`;
}

function reservationDestination(
  reservation: InterstellarCarrierReservation,
  routes: AgencyRoute[],
): string {
  const matchingRoute = routes.find((route) => (
    route.destination_x === reservation.arrival_x
    && route.destination_y === reservation.arrival_y
    && route.destination_z === reservation.arrival_z
  ));

  return matchingRoute?.destination_system_name
    ?? `[${formatSystemCoordinate(reservation.arrival_x, reservation.arrival_y, reservation.arrival_z)}]`;
}

function RouteCard({
  route,
  now,
  credits,
  hasReservation,
  canReserve,
  booking,
  onReserve,
}: {
  route: AgencyRoute;
  now: number;
  credits: number;
  hasReservation: boolean;
  canReserve: boolean;
  booking: boolean;
  onReserve: (route: AgencyRoute) => void;
}) {
  const departureMs = Date.parse(route.next_departure_at);
  const departureSeconds = Number.isFinite(departureMs) ? (departureMs - now) / 1000 : 0;
  const reservationClosesMs = route.reservation_closes_at
    ? Date.parse(route.reservation_closes_at)
    : Number.POSITIVE_INFINITY;
  const reservationOpen = route.is_current_port
    && route.phase === "loading"
    && now < reservationClosesMs;
  const hasSeats = route.available_seats > 0;
  const enoughCredits = credits >= route.fare_credits;
  const enabled = canReserve && !hasReservation && reservationOpen && hasSeats && enoughCredits;

  let disabledReason = "";
  if (!canReserve) disabledReason = "Acopla la nave en un planeta antes de reservar.";
  else if (hasReservation) disabledReason = "Ya tienes una reserva activa.";
  else if (!route.is_current_port) disabledReason = "Disponible cuando el porta-nave regrese a este sistema.";
  else if (route.phase === "last_call") disabledReason = "La reserva cerró; última llamada solo en el puerto.";
  else if (!reservationOpen) disabledReason = "La ventana de reserva está cerrada.";
  else if (!hasSeats) disabledReason = "No quedan plazas para esta salida.";
  else if (!enoughCredits) disabledReason = "Créditos insuficientes.";

  return (
    <article className="travel-agency-route">
      <div className="travel-agency-route__top">
        <div className="travel-agency-route__destination">
          <span className="travel-agency-route__icon"><ArrowUpRight size={16} /></span>
          <div>
            <strong>{route.destination_system_name}</strong>
            <span>[{formatSystemCoordinate(route.destination_x, route.destination_y, route.destination_z)}]</span>
          </div>
        </div>
        <span className={`travel-agency-phase travel-agency-phase--${route.phase}`}>
          {routePhaseLabel(route)}
        </span>
      </div>

      <div className="travel-agency-route__stats">
        <div>
          <span><Clock3 size={12} /> Próxima salida</span>
          <strong>{formatDuration(departureSeconds)}</strong>
        </div>
        <div>
          <span><Ticket size={12} /> Plazas libres</span>
          <strong>
            {route.availability_is_next_cycle
              ? `${route.seat_capacity} en próxima carga`
              : `${route.available_seats} / ${route.seat_capacity}`}
          </strong>
        </div>
        <div>
          <span><Wallet size={12} /> Billete</span>
          <strong>{formatCredits(route.fare_credits)}</strong>
        </div>
      </div>

      {reservationOpen ? (
        <p className="travel-agency-route__cutoff">
          Reserva hasta {new Date(reservationClosesMs).toLocaleTimeString("es-ES", { hour: "2-digit", minute: "2-digit" })}
        </p>
      ) : null}

      <div className="travel-agency-route__action">
        <button
          type="button"
          className="travel-agency-button"
          disabled={!enabled || booking}
          onClick={() => onReserve(route)}
        >
          {booking ? <LoaderCircle className="travel-agency-spin" size={14} /> : <Ticket size={14} />}
          Reservar asiento
        </button>
        {!enabled ? <span>{disabledReason}</span> : <span>Asiento garantizado hasta el cierre de carga</span>}
      </div>
    </article>
  );
}

export function TravelAgency({
  ship,
  system,
  now,
  canReserve,
  onShipUpdated,
}: TravelAgencyProps) {
  const [routes, setRoutes] = useState<AgencyRoute[]>([]);
  const [activeReservation, setActiveReservation] = useState<InterstellarCarrierReservation | null>(null);
  const [loading, setLoading] = useState(true);
  const [refreshing, setRefreshing] = useState(false);
  const [bookingCarrierId, setBookingCarrierId] = useState<string | null>(null);
  const [cancelling, setCancelling] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);

  const loadAgency = useCallback(async (initial = false) => {
    if (initial) setLoading(true);
    else setRefreshing(true);

    const [routeResult, reservationResult] = await Promise.all([
      supabase.rpc("get_interstellar_carrier_agency"),
      supabase
        .from("interstellar_carrier_reservations")
        .select("*")
        .eq("ship_id", ship.id)
        .in("status", ["reserved", "boarded", "in_transit"])
        .maybeSingle(),
    ]);

    if (routeResult.error || reservationResult.error) {
      setError(
        routeResult.error?.message
          ?? reservationResult.error?.message
          ?? "No se pudo consultar la agencia de viajes.",
      );
    } else {
      setRoutes(routeResult.data ?? []);
      setActiveReservation(reservationResult.data);
      setError(null);
    }

    setLoading(false);
    setRefreshing(false);
  }, [ship.id]);

  useEffect(() => {
    let active = true;
    let syncing = false;

    const sync = async (initial = false) => {
      if (syncing || !active) return;
      syncing = true;
      if (initial) setLoading(true);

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
        if (routeResult.error || reservationResult.error) {
          setError(
            routeResult.error?.message
              ?? reservationResult.error?.message
              ?? "No se pudo consultar la agencia de viajes.",
          );
        } else {
          setRoutes(routeResult.data ?? []);
          setActiveReservation(reservationResult.data);
          setError(null);
        }
        setLoading(false);
        setRefreshing(false);
      }

      syncing = false;
    };

    void sync(true);
    const timer = window.setInterval(() => { void sync(); }, 5000);

    return () => {
      active = false;
      window.clearInterval(timer);
    };
  }, [ship.id]);

  async function handleReserve(route: AgencyRoute) {
    setBookingCarrierId(route.carrier_id);
    setNotice(null);
    setError(null);

    const { data, error: reserveError } = await supabase.rpc("reserve_interstellar_carrier", {
      p_carrier_id: route.carrier_id,
    });

    if (reserveError) {
      setError(reservationErrorMessage(reserveError.message));
      setBookingCarrierId(null);
      await loadAgency();
      return;
    }

    if (!data) {
      setError("El servidor no devolvió los datos de la reserva.");
      setBookingCarrierId(null);
      return;
    }

    setNotice(data.status === "boarded"
      ? "Reserva confirmada. Tu nave ya está embarcada en el porta-nave."
      : "Reserva confirmada. El asiento queda garantizado; el embarque será automático al llegar al planeta-puerto.");
    setBookingCarrierId(null);
    await loadAgency();
    onShipUpdated();
  }

  async function handleCancelReservation() {
    if (!activeReservation || activeReservation.status !== "reserved") return;

    setCancelling(true);
    setNotice(null);
    setError(null);

    const { data, error: cancelError } = await supabase.rpc("cancel_interstellar_carrier_reservation", {
      p_reservation_id: activeReservation.id,
    });

    if (cancelError) {
      setError(reservationErrorMessage(cancelError.message));
      setCancelling(false);
      return;
    }

    if (data?.status === "cancelled") {
      setNotice(`Reserva cancelada. Reembolso: ${formatCredits(data.refunded_credits)}.`);
    } else if (data?.status === "expired") {
      setNotice("La reserva había vencido; la plaza se liberó sin reembolso.");
    } else {
      setNotice("El servidor actualizó el estado de la reserva.");
    }

    setCancelling(false);
    await loadAgency();
    onShipUpdated();
  }

  const currentCoordinate = formatSystemCoordinate(system.x, system.y, system.z);

  return (
    <section className="travel-agency">
      <header className="travel-agency__header">
        <div>
          <p className="port-eyebrow">Transporte intersistémico</p>
          <h1>Agencia de viajes</h1>
          <p>Rutas desde [{currentCoordinate}] · {system.name}</p>
        </div>
        <button
          type="button"
          className="travel-agency__refresh"
          onClick={() => { void loadAgency(); }}
          disabled={refreshing || loading}
          aria-label="Actualizar rutas"
          title="Actualizar rutas"
        >
          {refreshing ? <LoaderCircle className="travel-agency-spin" size={16} /> : <Compass size={16} />}
        </button>
      </header>

      {notice ? (
        <div className="travel-agency-notice" role="status">
          <CheckCircle2 size={15} />
          <span>{notice}</span>
        </div>
      ) : null}

      {error ? <p className="travel-agency-error" role="alert">{error}</p> : null}

      {activeReservation ? (
        <section className="travel-agency-reservation">
          <div className="travel-agency-reservation__heading">
            <span><Ticket size={14} /> Tu reserva activa</span>
            <strong>
              {activeReservation.status === "reserved"
                ? "RESERVADO"
                : activeReservation.status === "boarded"
                  ? "EMBARCADO"
                  : "EN TRÁNSITO"}
            </strong>
          </div>
          <div className="travel-agency-reservation__body">
            <div>
              <strong>{reservationDestination(activeReservation, routes)}</strong>
              <span>Billete · {formatCredits(activeReservation.ticket_fare_credits)}</span>
            </div>
            {activeReservation.status === "reserved" ? (
              <button
                type="button"
                className="travel-agency-cancel"
                onClick={() => { void handleCancelReservation(); }}
                disabled={cancelling}
              >
                {cancelling ? <LoaderCircle className="travel-agency-spin" size={13} /> : null}
                Cancelar
              </button>
            ) : (
              <span className="travel-agency-reservation__locked">Billete utilizado</span>
            )}
          </div>
        </section>
      ) : null}

      <div className="travel-agency__section-title">
        <div>
          <h2>Rutas disponibles</h2>
          <span>{routes.length} {routes.length === 1 ? "conexión adyacente" : "conexiones adyacentes"}</span>
        </div>
        <span className="travel-agency__clock">Hora del servidor</span>
      </div>

      {loading ? (
        <div className="travel-agency-loading">
          <LoaderCircle className="travel-agency-spin" size={18} />
          <span>Consultando horarios y disponibilidad…</span>
        </div>
      ) : routes.length === 0 ? (
        <div className="travel-agency-empty">
          <MapPin size={20} />
          <strong>No hay rutas adyacentes</strong>
          <span>Desde este sistema no existe un porta-nave hacia otro sistema.</span>
        </div>
      ) : (
        <div className="travel-agency__routes">
          {routes.map((route) => (
            <RouteCard
              key={route.carrier_id}
              route={route}
              now={now}
              credits={ship.credits}
              hasReservation={Boolean(activeReservation)}
              canReserve={canReserve}
              booking={bookingCarrierId === route.carrier_id}
              onReserve={(selectedRoute) => { void handleReserve(selectedRoute); }}
            />
          ))}
        </div>
      )}

      <footer className="travel-agency__footer">
        <span>Una reserva garantiza un asiento hasta el minuto 1:45 de carga.</span>
        <span>El salto dura 6 horas reales.</span>
      </footer>
    </section>
  );
}
