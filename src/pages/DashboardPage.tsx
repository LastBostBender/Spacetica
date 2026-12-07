import { useEffect, useRef, useState } from "react";
import {
  ArrowLeftRight,
  ClipboardList,
  FlaskConical,
  Fuel,
  Globe2,
  LogOut,
  MapPin,
  Orbit,
  Shield,
  Ship as ShipIcon,
  Utensils,
  Users,
  Warehouse,
  Wrench,
  X,
} from "lucide-react";
import type { LucideIcon } from "lucide-react";
import { useNavigate } from "react-router-dom";
import { HangarPanel, type HangarView } from "../components/hangar/HangarPanel";
import { useAuth } from "../hooks/useAuth";
import { useShip } from "../hooks/useShip";
import { supabase } from "../lib/supabase";
import { withWindowContext } from "../lib/navigation";
import type { Planet, Tables } from "../types/database";

type SectionId = "carrier" | "hangar" | "workshop" | "crew" | "missions" | "research" | "ship";
type TravelConfig = Tables<"planetary_travel_config">;
type PlanetaryTravel = Tables<"ship_planetary_travels">;

type NavigationItem = {
  id: SectionId;
  label: string;
  icon: LucideIcon;
};

const navigationItems: NavigationItem[] = [
  { id: "carrier", label: "Perfil de porta-nave", icon: Globe2 },
  { id: "hangar", label: "Hangar", icon: Warehouse },
  { id: "workshop", label: "Taller", icon: Wrench },
  { id: "crew", label: "Tripulación", icon: Users },
  { id: "missions", label: "Misiones", icon: ClipboardList },
  { id: "research", label: "Investigación", icon: FlaskConical },
  { id: "ship", label: "Perfil de nave", icon: ShipIcon },
];

function formatAxisCoordinate(value: number): string {
  if (value === 0) return "A";
  return `${value < 0 ? "-" : ""}${String.fromCharCode(65 + Math.abs(value))}`;
}

function resourcePercentage(current: number, maximum: number): number {
  if (maximum <= 0) return 0;
  return Math.round((current / maximum) * 100);
}

function ResourceIndicator({
  icon: Icon,
  label,
  current,
  maximum,
}: {
  icon: LucideIcon;
  label: string;
  current: number;
  maximum: number;
}) {
  const percentage = resourcePercentage(current, maximum);

  return (
    <div
      className="port-resource"
      role="meter"
      aria-label={label}
      aria-valuemin={0}
      aria-valuemax={100}
      aria-valuenow={percentage}
      title={`${label}: ${current} / ${maximum}`}
    >
      <Icon size={14} strokeWidth={1.8} aria-hidden="true" />
      <span>{percentage} %</span>
    </div>
  );
}

function SectionIntro({
  eyebrow,
  title,
  description,
}: {
  eyebrow: string;
  title: string;
  description: string;
}) {
  return (
    <section className="port-section-intro">
      <p className="port-eyebrow">{eyebrow}</p>
      <h1>{title}</h1>
      <p>{description}</p>
    </section>
  );
}

function travelErrorMessage(message: string): string {
  if (message.includes("TRAVEL_RULES_NOT_CONFIGURED")) {
    return "El sistema de viaje todavía no tiene configuradas sus reglas de tiempo, velocidad y consumo.";
  }
  if (message.includes("INSUFFICIENT_FUEL") || message.includes("NO_FUEL_TO_MOVE")) {
    return "No queda combustible suficiente para iniciar el movimiento.";
  }
  if (message.includes("NO_ACTIVE_TRIP")) {
    return "La nave ya no tiene un viaje activo que detener.";
  }
  if (message.includes("TRIP_ALREADY_ARRIVED")) {
    return "La nave ya ha llegado al destino.";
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
  return "No se pudo iniciar el viaje. Vuelve a intentarlo.";
}

export function DashboardPage() {
  const { user } = useAuth();
  const { ship, system, loading, error, refresh } = useShip();
  const navigate = useNavigate();
  const [activeSection, setActiveSection] = useState<SectionId | null>("hangar");
  const [hangarView, setHangarView] = useState<HangarView>("planetary");
  const [planets, setPlanets] = useState<Planet[]>([]);
  const [travelConfig, setTravelConfig] = useState<TravelConfig | null>(null);
  const [activeTravel, setActiveTravel] = useState<PlanetaryTravel | null>(null);
  const [hangarLoading, setHangarLoading] = useState(false);
  const [startingTravel, setStartingTravel] = useState(false);
  const [stoppingTravel, setStoppingTravel] = useState(false);
  const [travelError, setTravelError] = useState<string | null>(null);
  const [now, setNow] = useState(Date.now());
  const [serverClockOffsetMs, setServerClockOffsetMs] = useState(0);
  const resolvingTrip = useRef<string | null>(null);

  useEffect(() => {
    if (!loading && !error && !ship) {
      navigate(withWindowContext("/create-ship"), { replace: true });
    }
  }, [loading, error, ship, navigate]);

  useEffect(() => {
    const timer = window.setInterval(() => setNow(Date.now()), 1000);
    return () => window.clearInterval(timer);
  }, []);

  useEffect(() => {
    let active = true;

    async function loadHangarState() {
      if (!ship || !system) return;

      setHangarLoading(true);
      const { data: resolvedCount, error: resolveError } = await supabase.rpc("resolve_planetary_travel");

      if (!active) return;
      // Re-read ship state even when the worker just completed or interrupted
      // a route, then continue loading the orbital lanes and travel config.
      if ((resolvedCount ?? 0) > 0) refresh();

      // Use PostgreSQL time rather than assuming the device clock is exact.
      const clockRequestStartedAt = Date.now();
      const { data: serverTime, error: serverTimeError } = await supabase.rpc("get_server_time");
      const clockRequestFinishedAt = Date.now();
      if (!serverTimeError && serverTime) {
        const serverTimeMs = Date.parse(serverTime);
        if (Number.isFinite(serverTimeMs)) {
          const clientMidpoint = (clockRequestStartedAt + clockRequestFinishedAt) / 2;
          setServerClockOffsetMs(serverTimeMs - clientMidpoint);
        }
      }
      if (!active) return;

      const [planetResult, configResult, travelResult] = await Promise.all([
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
      ]);

      if (!active) return;

      if (resolveError || planetResult.error || configResult.error || travelResult.error) {
        setTravelError(
          resolveError?.message
            ?? planetResult.error?.message
            ?? configResult.error?.message
            ?? travelResult.error?.message
            ?? "No se pudo cargar el estado del hangar.",
        );
      } else {
        setPlanets(planetResult.data ?? []);
        setTravelConfig(configResult.data);
        setActiveTravel(travelResult.data);
        setTravelError(null);
      }

      setHangarLoading(false);
    }

    void loadHangarState();
    return () => { active = false; };
  }, [ship?.id, ship?.planet_number, system?.x, system?.y, system?.z, refresh]);

  useEffect(() => {
    if (!activeTravel) return;

    const tripId = activeTravel.id;
    let active = true;
    let syncing = false;

    async function syncTravelState() {
      if (syncing) return;
      syncing = true;

      const { error: resolveError } = await supabase.rpc("resolve_planetary_travel");
      if (!active) {
        syncing = false;
        return;
      }
      if (resolveError) {
        setTravelError(resolveError.message);
        syncing = false;
        return;
      }

      const { data: currentTrip, error: tripError } = await supabase
        .from("ship_planetary_travels")
        .select("*")
        .eq("id", tripId)
        .is("completed_at", null)
        .maybeSingle();

      if (!active) {
        syncing = false;
        return;
      }
      if (tripError) {
        setTravelError(tripError.message);
        syncing = false;
        return;
      }

      if (currentTrip) {
        setActiveTravel(currentTrip);
      } else {
        const { data: closedTrip } = await supabase
          .from("ship_planetary_travels")
          .select("status")
          .eq("id", tripId)
          .maybeSingle();

        if (active) {
          if (closedTrip?.status === "out_of_fuel") {
            setTravelError("La nave agotó el combustible y quedó detenida en el espacio.");
          } else {
            setTravelError(null);
          }
          setActiveTravel(null);
        }
      }

      refresh();
      syncing = false;
    }

    const timer = window.setInterval(() => { void syncTravelState(); }, 5000);
    void syncTravelState();

    return () => {
      active = false;
      window.clearInterval(timer);
    };
  }, [activeTravel?.id, refresh]);

  async function handleStartTravel(destinationPlanet: number) {
    setStartingTravel(true);
    setTravelError(null);

    const requestStartedAt = Date.now();
    const { data, error: startError } = await supabase.rpc("start_planetary_travel", {
      p_destination_planet: destinationPlanet,
    });
    const requestFinishedAt = Date.now();

    if (startError) {
      setTravelError(travelErrorMessage(startError.message));
      setStartingTravel(false);
      return;
    }

    if (data) {
      const serverDepartureMs = Date.parse(data.departed_at);
      if (Number.isFinite(serverDepartureMs)) {
        const clientMidpoint = (requestStartedAt + requestFinishedAt) / 2;
        setServerClockOffsetMs(serverDepartureMs - clientMidpoint);
      }
      setActiveTravel(data);
      refresh();
    } else {
      setTravelError("El servidor no devolvió el registro del viaje.");
    }

    setStartingTravel(false);
  }

  async function handleStopTravel() {
    setStoppingTravel(true);
    setTravelError(null);

    const { error: stopError } = await supabase.rpc("stop_planetary_travel");
    if (stopError) {
      setTravelError(travelErrorMessage(stopError.message));
      setStoppingTravel(false);
      return;
    }

    setActiveTravel(null);
    setHangarView("planetary");
    refresh();
    setStoppingTravel(false);
  }

  async function handleStartTravel(destinationPlanet: number) {
    setStartingTravel(true);
    setTravelError(null);

    const requestStartedAt = Date.now();
    const { data, error: startError } = await supabase.rpc("start_planetary_travel", {
      p_destination_planet: destinationPlanet,
    });
    const requestFinishedAt = Date.now();

    if (startError) {
      setTravelError(travelErrorMessage(startError.message));
      setStartingTravel(false);
      return;
    }

    if (data) {
      const serverDepartureMs = Date.parse(data.departed_at);
      if (Number.isFinite(serverDepartureMs)) {
        const clientMidpoint = (requestStartedAt + requestFinishedAt) / 2;
        setServerClockOffsetMs(serverDepartureMs - clientMidpoint);
      }
      setActiveTravel(data);
      refresh();
    } else {
      setTravelError("El servidor no devolvió el registro del viaje.");
    }

    setStartingTravel(false);
  }

  async function handleSignOut() {
    const { error: signOutError } = await supabase.auth.signOut();
    if (!signOutError) navigate(withWindowContext("/login"), { replace: true });
  }

  if (loading) {
    return <main className="port-state"><p>Localizando nave…</p></main>;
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

  const coordinate = [
    formatAxisCoordinate(system.x),
    formatAxisCoordinate(system.y),
    formatAxisCoordinate(system.z),
  ].join(", ");
  const isAtJumpPort = ship.planet_number === system.jump_port_planet;

  return (
    <main className="port-layout">
      <header className="port-head">
        <div className="port-head__brand" aria-label="Spacetica">SPT</div>
        <div className="port-head__resources" aria-label="Estado de recursos">
          <ResourceIndicator icon={Fuel} label="Combustible" current={ship.fuel} maximum={ship.max_fuel} />
          <ResourceIndicator icon={Utensils} label="Alimento" current={ship.food} maximum={ship.max_food} />
          <ResourceIndicator icon={Shield} label="Integridad del casco" current={ship.hull_integrity} maximum={ship.max_hull} />
        </div>
      </header>

      <div className="port-workspace">
        <aside className="port-sidebar" aria-label="Secciones del juego">
          <nav className="port-sidebar__navigation">
            {navigationItems.map((item) => {
              const Icon = item.icon;
              const selected = activeSection === item.id;

              return (
                <button
                  key={item.id}
                  type="button"
                  className={`port-sidebar__button${selected ? " is-active" : ""}`}
                  aria-label={item.label}
                  aria-pressed={selected}
                  title={item.label}
                  onClick={() => setActiveSection(item.id)}
                >
                  <Icon size={19} strokeWidth={1.7} />
                </button>
              );
            })}
          </nav>

          <div className="port-sidebar__footer">
            <button
              type="button"
              className="port-sidebar__button"
              aria-label="Cerrar sección"
              title="Cerrar sección"
              onClick={() => setActiveSection(null)}
            >
              <X size={19} strokeWidth={1.7} />
            </button>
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

        {activeSection === "hangar" && !activeTravel ? (
          <nav className="port-subnav" aria-label="Vistas del hangar">
            <button
              type="button"
              className={`port-subnav__button${hangarView === "planetary" ? " is-active" : ""}`}
              aria-label="Viaje de planeta a planeta"
              aria-pressed={hangarView === "planetary"}
              onClick={() => setHangarView("planetary")}
              title="Viaje de planeta a planeta"
            >
              <ArrowLeftRight size={16} strokeWidth={1.8} />
            </button>
            <button
              type="button"
              className={`port-subnav__button${hangarView === "zones" ? " is-active" : ""}`}
              aria-label="Zonas interplanetarias"
              aria-pressed={hangarView === "zones"}
              disabled={Boolean(activeTravel)}
              onClick={() => setHangarView("zones")}
              title={activeTravel ? "La gradilla no está activa durante el tránsito" : "Zonas interplanetarias"}
            >
              <Orbit size={16} strokeWidth={1.8} />
            </button>
          </nav>
        ) : null}

        <section className="port-main" aria-live="polite">
          {!activeSection ? (
            <div className="port-overview">
              <p className="port-eyebrow">Puerto / Ubicación actual</p>
              <h1>{system.name}</h1>
              <p className="port-coordinate">[{coordinate}]</p>
              <div className="port-location-card">
                <MapPin size={17} />
                <div>
                  <strong>Planeta {ship.planet_number}</strong>
                  <span>{isAtJumpPort ? "Puerto de salto" : "Ubicación planetaria"}</span>
                </div>
              </div>
            </div>
          ) : null}

          {activeSection === "carrier" ? (
            <SectionIntro
              eyebrow="Transporte entre sistemas"
              title="Perfil de porta-nave"
              description="El porta-nave permitirá realizar saltos entre sistemas solares y conectar las coordenadas del universo. Su funcionamiento y sus operaciones se definirán en una etapa posterior."
            />
          ) : null}

          {activeSection === "hangar" ? (
            <div className="port-hangar-view">
              {hangarLoading ? (
                <div className="hangar-loading">Resolviendo ubicación y estado del tránsito…</div>
              ) : (
                <HangarPanel
                  view={hangarView}
                  ship={ship}
                  system={system}
                  planets={planets}
                  travelConfig={travelConfig}
                  activeTravel={activeTravel}
                  now={now + serverClockOffsetMs}
                  starting={startingTravel}
                  stopping={stoppingTravel}
                  travelError={travelError}
                  onStartTravel={(destinationPlanet) => { void handleStartTravel(destinationPlanet); }}
                  onStopTravel={() => { void handleStopTravel(); }}
                />
              )}
            </div>
          ) : null}

          {activeSection === "workshop" ? (
            <SectionIntro
              eyebrow="Servicios planetarios"
              title="Taller"
              description="Aquí se gestionarán las reparaciones y mejoras de la nave. La disponibilidad dependerá de las instalaciones asignadas al planeta."
            />
          ) : null}

          {activeSection === "crew" ? (
            <SectionIntro
              eyebrow="Personal de a bordo"
              title="Tripulación"
              description="Esta sección reunirá la información y la gestión de los tripulantes que acompañan al comandante."
            />
          ) : null}

          {activeSection === "missions" ? (
            <SectionIntro
              eyebrow="Tablón del puerto"
              title="Misiones"
              description="Aquí se publicarán los encargos disponibles y el seguimiento de las misiones aceptadas. El primer ciclo será aceptar, transportar y entregar bienes."
            />
          ) : null}

          {activeSection === "research" ? (
            <SectionIntro
              eyebrow="Desarrollo tecnológico"
              title="Investigación"
              description="Esta sección reunirá los proyectos de investigación y el progreso tecnológico de la nave."
            />
          ) : null}

          {activeSection === "ship" ? (
            <div className="port-ship-profile">
              <SectionIntro
                eyebrow="Registro de nave"
                title={ship.name}
                description="Perfil y capacidades actuales de tu nave."
              />
              <div className="port-profile-grid">
                <div><span>Clase</span><strong>{ship.class}</strong></div>
                <div><span>Integridad</span><strong>{ship.hull_integrity} / {ship.max_hull}</strong></div>
                <div><span>Combustible</span><strong>{ship.fuel} / {ship.max_fuel}</strong></div>
                <div><span>Alimento</span><strong>{ship.food} / {ship.max_food}</strong></div>
                <div><span>Créditos</span><strong>{ship.credits.toLocaleString("es-ES")}</strong></div>
                <div><span>Ubicación</span><strong>[{coordinate}] · P{ship.planet_number}</strong></div>
              </div>
            </div>
          ) : null}
        </section>
      </div>
    </main>
  );
}
