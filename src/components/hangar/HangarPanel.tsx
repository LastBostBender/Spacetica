import { useEffect, useState } from "react";
import { AlertTriangle, ArrowLeftRight, Clock3, Orbit, Rocket } from "lucide-react";
import {
  getOrbitalDistance,
  getOrbitalPosition,
} from "../../lib/orbits";
import type { Planet, Ship, System, Tables } from "../../types/database";

export type HangarView = "planetary" | "zones";
type TravelConfig = Tables<"planetary_travel_config">;
type PlanetaryTravel = Tables<"ship_planetary_travels">;

type HangarPanelProps = {
  view: HangarView;
  ship: Ship;
  system: System;
  planets: Planet[];
  travelConfig: TravelConfig | null;
  activeTravel: PlanetaryTravel | null;
  now: number;
  systemCoordinate: string;
  onToggleView: () => void;
  starting: boolean;
  stopping: boolean;
  travelError: string | null;
  onStartTravel: (destinationPlanet: number) => void;
  onStopTravel: () => void;
};

function elapsedOrbitalUnits(at: number, system: System, secondsPerUnit: number): number {
  return Math.max(0, (at - new Date(system.orbit_epoch).getTime()) / 1000 / secondsPerUnit);
}

function formatDuration(seconds: number): string {
  const total = Math.max(0, Math.ceil(seconds));
  const hours = Math.floor(total / 3600);
  const minutes = Math.floor((total % 3600) / 60);
  const remainingSeconds = total % 60;

  if (hours > 0) return `${hours} h ${minutes} min`;
  if (minutes > 0) return `${minutes} min ${remainingSeconds} s`;
  return `${remainingSeconds} s`;
}

function StatLine({ label, value }: { label: string; value: string }) {
  return (
    <div className="hangar-travel-stat">
      <span>{label}</span>
      <strong>{value}</strong>
    </div>
  );
}

function phaseFromCoordinates(x: number, y: number): number {
  const phase = Math.atan2(y, x) / (Math.PI * 2);
  return ((phase % 1) + 1) % 1;
}

function getPlanetName(planets: Planet[], planetNumber: number): string {
  return planets.find((planet) => planet.planet_number === planetNumber)?.name
    ?? "Nombre desconocido";
}

function HangarHeader({
  planetName,
  systemCoordinate,
  view,
  disabled,
  onToggleView,
}: {
  planetName: string;
  systemCoordinate: string;
  view: HangarView;
  disabled: boolean;
  onToggleView: () => void;
}) {
  const NavigationIcon = view === "planetary" ? Orbit : ArrowLeftRight;
  const actionLabel = view === "planetary"
    ? "Mostrar espacio interplanetario"
    : "Mostrar viajes planeta a planeta";

  return (
    <header className="hangar-header">
      <div className="hangar-header__location">
        <span className="hangar-header__prefix">Hangar:</span>
        <strong title={planetName}>{planetName}</strong>
        <span className="hangar-header__separator">•</span>
        <span className="hangar-header__coordinates">[{systemCoordinate}]</span>
      </div>
      <div className="hangar-header__navigation">
        <span>Panel de navegación</span>
        <button
          type="button"
          className="hangar-header__toggle"
          aria-label={actionLabel}
          aria-pressed={view === "zones"}
          title={disabled ? "Disponible al finalizar el tránsito" : actionLabel}
          disabled={disabled}
          onClick={onToggleView}
        >
          <NavigationIcon size={16} strokeWidth={1.8} />
        </button>
      </div>
    </header>
  );
}

function PlanetGlyph() {
  return (
    <svg
      className="hangar-orbit-marker__icon"
      viewBox="0 0 24 24"
      fill="none"
      aria-hidden="true"
    >
      <ellipse
        cx="12"
        cy="12"
        rx="10.2"
        ry="4.1"
        transform="rotate(-28 12 12)"
        stroke="currentColor"
        strokeWidth="1.35"
        opacity="0.9"
      />
      <circle cx="12" cy="12" r="5.5" fill="currentColor" opacity="0.2" />
      <path
        d="M8.2 9.2c1.2-1.7 3.5-2.8 5.8-2.3M7 12.8c1.8 1 4.2 1.3 6.4.6"
        stroke="currentColor"
        strokeWidth="1.15"
        strokeLinecap="round"
        opacity="0.95"
      />
      <path
        d="M4.3 15.9c2.2 1.2 5.1 1.3 7.7.4"
        stroke="currentColor"
        strokeWidth="1.5"
        strokeLinecap="round"
      />
    </svg>
  );
}

function PlanetaryMap({
  planets,
  elapsedUnits,
  ship,
  selectedPlanet,
  transit,
  now,
  onSelectPlanet,
}: {
  planets: Planet[];
  elapsedUnits: number;
  ship: Ship;
  selectedPlanet: number | null;
  transit: PlanetaryTravel | null;
  now: number;
  onSelectPlanet?: (planetNumber: number) => void;
}) {
  const orderedPlanets = [...planets].sort(
    (first, second) => first.planet_number - second.planet_number,
  );
  const markers = orderedPlanets.map((planet) => ({
    planet,
    phase: getOrbitalPosition(planet, elapsedUnits).phase,
  }));

  let transitPosition: { phase: number; row: number } | null = null;
  if (transit) {
    const originIndex = orderedPlanets.findIndex(
      (planet) => planet.planet_number === transit.origin_planet,
    );
    const destinationIndex = orderedPlanets.findIndex(
      (planet) => planet.planet_number === transit.destination_planet,
    );

    if (originIndex >= 0 && destinationIndex >= 0) {
      const startPhase = phaseFromCoordinates(
        transit.route_start_x,
        transit.route_start_y,
      );
      const endPhase = phaseFromCoordinates(
        transit.route_end_x,
        transit.route_end_y,
      );
      const departure = new Date(transit.departed_at).getTime();
      const arrival = new Date(transit.arrives_at).getTime();
      const duration = Math.max(0, arrival - departure);
      const progress = duration <= 0
        ? 1
        : Math.max(0, Math.min(1, (now - departure) / duration));

      transitPosition = {
        phase: startPhase + (endPhase - startPhase) * progress,
        row: ((originIndex + (destinationIndex - originIndex) * progress + 0.5)
          / Math.max(orderedPlanets.length, 1)) * 100,
      };
    }
  }

  const freeShipPlanetIndex = ship.space_x !== null && ship.space_y !== null
    ? orderedPlanets.findIndex((planet) => planet.planet_number === ship.planet_number)
    : -1;
  const freeShipPhase = freeShipPlanetIndex >= 0 && ship.space_x !== null && ship.space_y !== null
    ? phaseFromCoordinates(ship.space_x, ship.space_y)
    : null;

  return (
    <div
      className={"hangar-orbit-map hangar-orbit-map--line" + (transit ? " is-transit" : "")}
      aria-label={`Fases orbitales individuales: ${orderedPlanets.length} planetas`}
    >
      <div className="hangar-orbit-track">
        {markers.map(({ planet, phase }) => {
          const isSelected = planet.planet_number === selectedPlanet;
          const isCurrent = planet.planet_number === ship.planet_number
            && ship.space_x === null;
          const primaryOpacity =
            phase < 0.035
              ? phase / 0.035
              : phase > 0.965
                ? (1 - phase) / 0.035
                : 1;
          const markerClass =
            "hangar-orbit-marker" +
            (isCurrent ? " is-current" : "") +
            (isSelected ? " is-selected" : "");

          return (
            <div className="hangar-orbit-segment" key={planet.planet_number}>
              <span className="hangar-orbit-segment__label" title={planet.name}>{planet.name}</span>
              <div className="hangar-orbit-segment__track">
                <span className="hangar-orbit-segment__line" aria-hidden="true" />
                <div
                  className="hangar-orbit-marker-wrap"
                  style={{
                    left: phase * 100 + "%",
                    opacity: primaryOpacity * (transit ? 0.22 : 1),
                  }}
                >
                  <button
                    type="button"
                    className={markerClass}
                    aria-label={
                      "Seleccionar " +
                      planet.name +
                      (isCurrent ? ", ubicación actual" : "")
                    }
                    aria-pressed={isSelected}
                    title={planet.name}
                    disabled={!onSelectPlanet || isCurrent || Boolean(transit)}
                    onClick={() => onSelectPlanet?.(planet.planet_number)}
                  >
                    <PlanetGlyph />
                  </button>
                </div>

                {phase < 0.035 ? (
                  <div
                    className="hangar-orbit-marker-wrap hangar-orbit-marker-wrap--ghost"
                    style={{
                      left: "96.5%",
                      opacity: (1 - phase / 0.035) * (transit ? 0.22 : 1),
                    }}
                    aria-hidden="true"
                  >
                    <span className={markerClass + " hangar-orbit-marker__ghost"}><PlanetGlyph /></span>
                  </div>
                ) : null}

                {phase > 0.965 ? (
                  <div
                    className="hangar-orbit-marker-wrap hangar-orbit-marker-wrap--ghost"
                    style={{
                      left: "3.5%",
                      opacity: (1 - (1 - phase) / 0.035) * (transit ? 0.22 : 1),
                    }}
                    aria-hidden="true"
                  >
                    <span className={markerClass + " hangar-orbit-marker__ghost"}><PlanetGlyph /></span>
                  </div>
                ) : null}

                {freeShipPlanetIndex === orderedPlanets.findIndex(
                  (item) => item.planet_number === planet.planet_number,
                ) && freeShipPhase !== null ? (
                  <span
                    className="hangar-orbit-free-ship"
                    style={{ left: freeShipPhase * 100 + "%" }}
                    title="Nave detenida en espacio"
                    aria-label="Nave detenida en espacio"
                  >
                    <Rocket size={14} strokeWidth={1.9} aria-hidden="true" />
                  </span>
                ) : null}
              </div>
            </div>
          );
        })}

        {transitPosition ? (
          <div className="hangar-orbit-track__ship-layer" aria-hidden="true">
            <span
              className="hangar-orbit-track__ship"
              style={{
                left: transitPosition.phase * 100 + "%",
                top: transitPosition.row + "%",
              }}
            >
              <Rocket size={16} strokeWidth={1.9} aria-hidden="true" />
            </span>
          </div>
        ) : null}
      </div>

      <div className="hangar-orbit-map__legend" aria-label="Leyenda de fases orbitales">
        <span className="hangar-orbit-map__legend-item">
          <span className="hangar-orbit-map__legend-planet"><PlanetGlyph /></span>
          <span>Planeta</span>
        </span>
        {!transit ? (
          <span className="hangar-orbit-map__legend-item">
            <span className="hangar-orbit-map__legend-planet is-highlighted"><PlanetGlyph /></span>
            <span>Ubicación actual / destino</span>
          </span>
        ) : null}
        {(transit || freeShipPhase !== null) ? (
          <span className="hangar-orbit-map__legend-item">
            <span className="hangar-orbit-map__legend-ship"><Rocket size={14} strokeWidth={1.9} /></span>
            <span>{transit ? "Nave en tránsito" : "Nave detenida en espacio"}</span>
          </span>
        ) : null}
        <span className="hangar-orbit-map__legend-item">
          <i className="hangar-orbit-map__legend-phase" aria-hidden="true" />
          <span>Fase orbital · 0–360°</span>
        </span>
      </div>
    </div>
  );
}

function PlanetaryTravelView({
  ship,
  system,
  planets,
  travelConfig,
  activeTravel,
  now,
  starting,
  travelError,
  onStartTravel,
}: Omit<HangarPanelProps, "view" | "stopping" | "onStopTravel">) {
  const [selectedPlanet, setSelectedPlanet] = useState<number | null>(null);
  const shipIsInSpace = ship.space_x !== null && ship.space_y !== null;

  useEffect(() => {
    setSelectedPlanet(null);
  }, [ship.planet_number, ship.space_x, ship.space_y, activeTravel?.id]);

  const orbitalTimeUnit = travelConfig?.orbital_time_unit_seconds ?? null;
  const orbitalClockReady = Boolean(orbitalTimeUnit && orbitalTimeUnit > 0);
  const shipSpeed = travelConfig?.ship_speed ?? null;
  const shipSpeedReady = Boolean(shipSpeed && shipSpeed > 0);
  const fuelRate = travelConfig?.fuel_per_distance ?? null;
  const fuelRateReady = Boolean(fuelRate && fuelRate > 0);
  const elapsedUnits = orbitalClockReady && orbitalTimeUnit
    ? elapsedOrbitalUnits(now, system, orbitalTimeUnit)
    : 0;

  const origin = planets.find((planet) => planet.planet_number === ship.planet_number) ?? null;
  const destination = planets.find((planet) => planet.planet_number === selectedPlanet) ?? null;
  const destinationPosition = destination
    ? getOrbitalPosition(destination, elapsedUnits)
    : null;

  const rawDistance = orbitalClockReady && origin && destination && destinationPosition
    ? shipIsInSpace
      ? Math.hypot(
          Number(ship.space_x) - destinationPosition.x,
          Number(ship.space_y) - destinationPosition.y,
        )
      : getOrbitalDistance(origin, destination, elapsedUnits)
    : null;
  const distance = rawDistance !== null
    ? Math.round(rawDistance * 100_000_000) / 100_000_000
    : null;
  const durationSeconds = distance !== null && shipSpeedReady && orbitalTimeUnit && shipSpeed
    ? distance / shipSpeed * orbitalTimeUnit
    : null;
  const requiredFuel = distance !== null && fuelRateReady && fuelRate
    ? Math.round(distance * fuelRate * 100_000_000) / 100_000_000
    : null;
  const fuelAfter = requiredFuel !== null ? ship.fuel - requiredFuel : null;
  const hasEnoughFuel = fuelAfter !== null && fuelAfter >= 0;

  return (
    <div className="hangar-view hangar-orbital-view">
      <div className="hangar-orbital-layout">
        <section className="hangar-orbit-column">
          <div className="hangar-view-heading">
            <span className="hangar-view-heading__icon"><Orbit size={14} /></span>
            <div>
              <strong>Fases orbitales</strong>
                </div>
          </div>

          <PlanetaryMap
            planets={planets}
            elapsedUnits={elapsedUnits}
            ship={ship}
            selectedPlanet={selectedPlanet}
            transit={null}
            now={now}
            onSelectPlanet={setSelectedPlanet}
          />

          {!orbitalClockReady ? (
            <div className="hangar-config-note">
              <AlertTriangle size={13} />
              <span>Falta configurar el reloj orbital; se muestran las fases iniciales.</span>
            </div>
          ) : null}
        </section>

        <aside className="hangar-travel-card hangar-travel-footer" aria-label="Confirmación del viaje">
          <p className="port-eyebrow hangar-travel-footer__heading">
            Destino: <strong>{destination?.name ?? "—"}</strong>
          </p>

          <div className="hangar-travel-footer__body">
            <div className="hangar-travel-stats">
              <StatLine label="Distancia" value={distance !== null ? distance.toFixed(2) + " u" : "—"} />
              <StatLine label="Tiempo" value={durationSeconds !== null ? formatDuration(durationSeconds) : "—"} />
              <StatLine label="Consumo previsto" value={requiredFuel !== null ? requiredFuel.toFixed(2) + " u" : "—"} />
              <StatLine label="Al llegar" value={fuelAfter !== null ? Math.max(0, fuelAfter).toFixed(2) + " u" : "—"} />
            </div>

            <button
              type="button"
              className="hangar-confirm-button"
              disabled={!destination || distance === null || durationSeconds === null || requiredFuel === null || fuelAfter === null || !hasEnoughFuel || starting}
              onClick={() => destination && onStartTravel(destination.planet_number)}
            >
              {starting ? "…" : shipIsInSpace ? "Fijar nuevo rumbo" : "Confirmar"}
            </button>
          </div>

          {destination && !shipSpeedReady ? (
            <p className="hangar-travel-warning">Falta configurar la velocidad de la nave.</p>
          ) : null}

          {destination && !fuelRateReady ? (
            <p className="hangar-travel-warning">Falta definir el consumo de combustible por distancia.</p>
          ) : null}

          {destination && fuelAfter !== null && !hasEnoughFuel ? (
            <p className="hangar-travel-warning">
              Combustible insuficiente: faltan {Math.abs(fuelAfter).toFixed(2)} u.
            </p>
          ) : null}

          {shipIsInSpace ? (
            <p className="hangar-travel-empty">La nueva ruta parte de la posición donde se detuvo la nave.</p>
          ) : null}

          {travelError ? <p className="hangar-travel-error" role="alert">{travelError}</p> : null}
        </aside>
      </div>
    </div>
  );
}

function TransitView({
  ship,
  system,
  planets,
  travelConfig,
  activeTravel,
  now,
  stopping,
  onStopTravel,
}: Omit<HangarPanelProps, "view" | "starting" | "travelError" | "onStartTravel">) {
  if (!activeTravel) return null;

  const orbitalTimeUnit = activeTravel.orbital_time_unit_seconds;
  const elapsedUnits = elapsedOrbitalUnits(now, system, orbitalTimeUnit);
  const arrival = new Date(activeTravel.arrives_at).getTime();
  const remainingSeconds = Math.max(0, (arrival - now) / 1000);
  const originName = getPlanetName(planets, activeTravel.origin_planet);
  const destinationName = getPlanetName(planets, activeTravel.destination_planet);

  return (
    <div className="hangar-view hangar-transit-view">
      <div className="hangar-orbital-layout">
        <section className="hangar-orbit-column">
          <div className="hangar-view-heading">
            <span className="hangar-view-heading__icon"><Orbit size={14} /></span>
            <div>
              <strong>Trayectoria</strong>
            </div>
          </div>
          <PlanetaryMap
            planets={planets}
            elapsedUnits={elapsedUnits}
            ship={ship}
            selectedPlanet={null}
            transit={activeTravel}
            now={now}
          />
        </section>

        <section className="hangar-travel-card hangar-travel-footer hangar-transit-card" aria-label="Estado del tránsito">
          <div className="hangar-transit-footer__heading">
            <p className="port-eyebrow">
              Nave en tránsito: <strong>{originName} <span>→</span> {destinationName}</strong>
            </p>
            <div className="hangar-transit-time">
              <Clock3 size={15} />
              <strong>{formatDuration(remainingSeconds)}</strong>
            </div>
          </div>

          <div className="hangar-travel-footer__body">
            <div className="hangar-travel-stats">
              <StatLine label="Distancia" value={`${Number(activeTravel.distance).toFixed(2)} u`} />
              <StatLine label="Combustible consumido" value={`${Number(activeTravel.fuel_consumed).toFixed(2)} u`} />
              <StatLine label="Consumo total previsto" value={`${Number(activeTravel.fuel_cost).toFixed(2)} u`} />
              <StatLine label="Combustible a bordo" value={`${Number(ship.fuel).toFixed(2)} u`} />
            </div>
            <button
              type="button"
              className="hangar-stop-button"
              disabled={stopping}
              onClick={onStopTravel}
            >
              {stopping ? "Deteniendo…" : "Detener nave"}
            </button>
          </div>

        </section>
      </div>
    </div>
  );
}

function ZoneBand({
  title,
  planetA,
  planetB,
  planetAName,
  planetBName,
}: {
  title: string;
  planetA: number;
  planetB: number;
  planetAName: string;
  planetBName: string;
}) {
  return (
    <section className="hangar-zone-band">
      <div className="hangar-zone-band__heading">
        <strong>{title}</strong>
        <span>{planetAName} ↔ {planetBName}</span>
      </div>
      <div className="hangar-zone-grid" aria-label={`Seis columnas por seis filas compartidas entre ${planetAName} y ${planetBName}`}>
        {Array.from({ length: 6 }, (_, row) =>
          Array.from({ length: 6 }, (_, column) => (
            <div
              className="hangar-zone-cell"
              key={`${row}-${column}`}
              title={`Zona ${String.fromCharCode(65 + column)}${String(row + 1).padStart(2, "0")} · ${planetAName} ↔ ${planetBName}`}
            >
              <span>{String.fromCharCode(65 + column)}</span>
              <span>{String(row + 1).padStart(2, "0")}</span>
            </div>
          )),
        )}
      </div>
    </section>
  );
}

function InterplanetaryZonesView({
  ship,
  system,
  planets,
}: {
  ship: Ship;
  system: System;
  planets: Planet[];
}) {
  const currentPlanetName = getPlanetName(planets, ship.planet_number);
  const innerPlanetName = getPlanetName(planets, ship.planet_number - 1);
  const outerPlanetName = getPlanetName(planets, ship.planet_number + 1);
  const hasInnerNeighbor = ship.planet_number > 1;
  const hasOuterNeighbor = ship.planet_number < system.planet_count;

  return (
    <div className="hangar-view hangar-zones-view">
      <div className="hangar-zone-intro">
        <h2>Espacio entre planetas</h2>
      </div>

      <div className="hangar-zone-shell">
        {hasInnerNeighbor ? (
          <ZoneBand
            title="Zona hacia el planeta interior"
            planetA={ship.planet_number - 1}
            planetB={ship.planet_number}
            planetAName={innerPlanetName}
            planetBName={currentPlanetName}
          />
        ) : null}

        <div className="hangar-zone-planet">
          <span />
          <strong>{currentPlanetName}</strong>
          <span />
        </div>

        {hasOuterNeighbor ? (
          <ZoneBand
            title="Zona hacia el planeta exterior"
            planetA={ship.planet_number}
            planetB={ship.planet_number + 1}
            planetAName={currentPlanetName}
            planetBName={outerPlanetName}
          />
        ) : null}
      </div>

    </div>
  );
}

export function HangarPanel(props: HangarPanelProps) {
  const currentPlanetName = getPlanetName(props.planets, props.ship.planet_number);
  const content = props.activeTravel
    ? <TransitView {...props} />
    : props.view === "zones"
      ? <InterplanetaryZonesView ship={props.ship} system={props.system} planets={props.planets} />
      : <PlanetaryTravelView {...props} />;

  return (
    <div className="hangar-panel-shell">
      <HangarHeader
        planetName={currentPlanetName}
        systemCoordinate={props.systemCoordinate}
        view={props.view}
        disabled={Boolean(props.activeTravel)}
        onToggleView={props.onToggleView}
      />
      <div className="hangar-panel-content">{content}</div>
    </div>
  );
}
