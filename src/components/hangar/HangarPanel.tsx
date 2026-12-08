import { forwardRef, useEffect, useState } from "react";
import { AlertTriangle, ArrowLeftRight, Clock3, Globe2, Orbit, Rocket, Sun } from "lucide-react";
import type { LucideIcon, LucideProps } from "lucide-react";
import {
  getOrbitalDistance,
  getOrbitalPosition,
} from "../../lib/orbits";
import type { Planet, Ship, System, Tables } from "../../types/database";

export type HangarView = "planetary" | "zones";
type TravelConfig = Tables<"planetary_travel_config">;
type PlanetaryTravel = Tables<"ship_planetary_travels">;
type InterplanetaryTravel = Tables<"ship_interplanetary_travels">;

type HangarPanelProps = {
  view: HangarView;
  ship: Ship;
  system: System;
  planets: Planet[];
  travelConfig: TravelConfig | null;
  activeTravel: PlanetaryTravel | null;
  interplanetaryTravel: InterplanetaryTravel | null;
  now: number;
  systemCoordinate: string;
  onToggleView: () => void;
  starting: boolean;
  stopping: boolean;
  travelError: string | null;
  onStartTravel: (destinationPlanet: number) => void;
  onStopTravel: () => void;
  startingInterplanetaryTravel: boolean;
  returningInterplanetaryTravel: boolean;
  onStartInterplanetaryTravel: (side: ZoneSide, coordinate: string) => void;
  onReturnInterplanetaryTravel: () => void;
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

export const PlanetGlyph: LucideIcon = forwardRef<SVGSVGElement, LucideProps>(
  function PlanetGlyph({ size = 21, strokeWidth = 1.35, className }, ref) {
    return (
      <svg
        ref={ref}
        className={className ?? "hangar-orbit-marker__icon"}
        viewBox="0 0 24 24"
        width={size}
        height={size}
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
          strokeWidth={strokeWidth}
          opacity="0.9"
        />
        <circle cx="12" cy="12" r="5.5" fill="currentColor" opacity="0.2" />
        <path
          d="M8.2 9.2c1.2-1.7 3.5-2.8 5.8-2.3M7 12.8c1.8 1 4.2 1.3 6.4 0.6"
          stroke="currentColor"
          strokeWidth="1.15"
          strokeLinecap="round"
          opacity="0.95"
        />
        <path
          d="M4.3 15.9c2.2 1.2 5.1 1.3 7.7 0.4"
          stroke="currentColor"
          strokeWidth="1.5"
          strokeLinecap="round"
        />
      </svg>
    );
  },
);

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

type ZoneSide = "inner" | "outer";

type ZoneCellSelection = {
  side: ZoneSide;
  coordinate: string;
  row: number;
  column: number;
  steps: number;
  percentage: number;
};

function getZoneCellTravelTier(row: number, column: number) {
  const lateralSteps = Math.min(Math.abs(column - 2), Math.abs(column - 3));
  const steps = row + lateralSteps;
  const percentage = steps === 1 ? 15 : steps === 2 ? 25 : steps === 3 ? 50 : 75;

  return { steps, percentage, fraction: percentage / 100 };
}

function ZoneEndpoint({
  kind,
  name,
  current = false,
}: {
  kind: "planet" | "sun" | "galaxy";
  name: string;
  current?: boolean;
}) {
  const Icon = kind === "planet" ? Globe2 : kind === "sun" ? Sun : Orbit;

  return (
    <div className={`hangar-zone-endpoint is-${kind}${current ? " is-current" : ""}`}>
      <Icon size={17} strokeWidth={1.7} aria-hidden="true" />
      <strong title={name}>{name}</strong>
    </div>
  );
}

function ZoneBand({
  side,
  selection,
  onSelectCell,
  nearPlanetAt,
  disabled,
}: {
  side: ZoneSide;
  selection: ZoneCellSelection | null;
  onSelectCell: (selection: ZoneCellSelection) => void;
  nearPlanetAt: "start" | "end";
  disabled: boolean;
}) {
  const rows = nearPlanetAt === "end" ? [6, 5, 4, 3, 2, 1] : [1, 2, 3, 4, 5, 6];

  return (
    <section className={`hangar-zone-band is-${side}`}>
      <div
        className="hangar-zone-grid"
        role="group"
        aria-label={side === "inner" ? "Gradilla interior" : "Gradilla exterior"}
      >
        {rows.flatMap((row) =>
          Array.from({ length: 6 }, (_, column) => {
            const coordinate = `${String.fromCharCode(65 + column)}${row}`;
            const tier = getZoneCellTravelTier(row, column);
            const isSelected = selection?.side === side && selection.coordinate === coordinate;

            return (
              <button
                type="button"
                className={`hangar-zone-cell${isSelected ? " is-selected" : ""}`}
                key={coordinate}
                data-cost-tier={tier.percentage}
                aria-label={coordinate}
                aria-pressed={isSelected}
                title={coordinate}
                disabled={disabled}
                onClick={() =>
                  onSelectCell({
                    side,
                    coordinate,
                    row,
                    column,
                    steps: tier.steps,
                    percentage: tier.percentage,
                  })
                }
              >
                {coordinate}
              </button>
            );
          }),
        )}
      </div>
    </section>
  );
}

function InterplanetaryZonesView({
  ship,
  system,
  planets,
  travelConfig,
  interplanetaryTravel,
  now,
  startingInterplanetaryTravel,
  returningInterplanetaryTravel,
  travelError,
  onStartInterplanetaryTravel,
  onReturnInterplanetaryTravel,
}: {
  ship: Ship;
  system: System;
  planets: Planet[];
  travelConfig: TravelConfig | null;
  interplanetaryTravel: InterplanetaryTravel | null;
  now: number;
  startingInterplanetaryTravel: boolean;
  returningInterplanetaryTravel: boolean;
  travelError: string | null;
  onStartInterplanetaryTravel: (side: ZoneSide, coordinate: string) => void;
  onReturnInterplanetaryTravel: () => void;
}) {
  const [selection, setSelection] = useState<ZoneCellSelection | null>(null);
  const currentPlanet = planets.find((planet) => planet.planet_number === ship.planet_number) ?? null;
  const innerNeighbor = planets.find((planet) => planet.planet_number === ship.planet_number - 1) ?? null;
  const outerNeighbor = planets.find((planet) => planet.planet_number === ship.planet_number + 1) ?? null;
  const hasInnerNeighbor = Boolean(innerNeighbor);
  const hasOuterNeighbor = Boolean(outerNeighbor);
  const isInLocalZone = ship.local_zone_side !== null && ship.local_zone_coordinate !== null;
  const activeTrip = interplanetaryTravel?.completed_at === null ? interplanetaryTravel : null;
  const isReturning = activeTrip?.direction === "returning";
  const isLocked = Boolean(activeTrip || isInLocalZone);

  useEffect(() => {
    if (activeTrip) {
      const row = Number(activeTrip.coordinate.slice(1));
      const column = activeTrip.coordinate.charCodeAt(0) - 65;
      const tier = getZoneCellTravelTier(row, column);
      setSelection({
        side: activeTrip.side as ZoneSide,
        coordinate: activeTrip.coordinate,
        row,
        column,
        steps: tier.steps,
        percentage: activeTrip.tier_percent,
      });
      return;
    }

    if (isInLocalZone && ship.local_zone_side && ship.local_zone_coordinate) {
      const row = Number(ship.local_zone_coordinate.slice(1));
      const column = ship.local_zone_coordinate.charCodeAt(0) - 65;
      const tier = getZoneCellTravelTier(row, column);
      setSelection({
        side: ship.local_zone_side as ZoneSide,
        coordinate: ship.local_zone_coordinate,
        row,
        column,
        steps: tier.steps,
        percentage: interplanetaryTravel?.tier_percent ?? tier.percentage,
      });
      return;
    }

    if (!isLocked) setSelection(null);
  }, [
    activeTrip?.id,
    isInLocalZone,
    ship.local_zone_side,
    ship.local_zone_coordinate,
    interplanetaryTravel?.tier_percent,
    isLocked,
  ]);

  const orbitalTimeUnit = travelConfig?.orbital_time_unit_seconds ?? null;
  const shipSpeed = travelConfig?.ship_speed ?? null;
  const fuelRate = travelConfig?.fuel_per_distance ?? null;
  const elapsedUnits = orbitalTimeUnit && orbitalTimeUnit > 0
    ? elapsedOrbitalUnits(now, system, orbitalTimeUnit)
    : 0;

  const innerReferencePlanet = innerNeighbor ?? outerNeighbor;
  const outerReferencePlanet = outerNeighbor ?? innerNeighbor;
  const innerReferenceDistance = currentPlanet && innerReferencePlanet
    ? getOrbitalDistance(currentPlanet, innerReferencePlanet, elapsedUnits)
    : null;
  const outerReferenceDistance = currentPlanet && outerReferencePlanet
    ? getOrbitalDistance(currentPlanet, outerReferencePlanet, elapsedUnits)
    : null;
  const referenceDistance = selection
    ? selection.side === "inner" ? innerReferenceDistance : outerReferenceDistance
    : null;
  const travelFraction = selection ? selection.percentage / 100 : null;
  const previewDistance = referenceDistance !== null && travelFraction !== null
    ? referenceDistance * travelFraction
    : null;
  const previewDurationSeconds = previewDistance !== null
    && orbitalTimeUnit !== null
    && orbitalTimeUnit > 0
    && shipSpeed !== null
    && shipSpeed > 0
    ? previewDistance / shipSpeed * orbitalTimeUnit
    : null;
  const previewFuel = previewDistance !== null && fuelRate !== null && fuelRate > 0
    ? previewDistance * fuelRate
    : null;

  const displayDistance = activeTrip?.distance ?? interplanetaryTravel?.distance ?? previewDistance;
  const displayDuration = activeTrip
    ? Math.max(0, (new Date(activeTrip.arrives_at).getTime() - now) / 1000)
    : activeTrip === null && isInLocalZone
      ? interplanetaryTravel
        ? Number(interplanetaryTravel.distance) / Number(interplanetaryTravel.ship_speed)
          * Number(interplanetaryTravel.orbital_time_unit_seconds)
        : null
      : previewDurationSeconds;
  const displayFuel = activeTrip?.fuel_cost ?? interplanetaryTravel?.fuel_cost ?? previewFuel;
  const fuelStillRequired = activeTrip
    ? Math.max(0, Number(activeTrip.fuel_cost) - Number(activeTrip.fuel_consumed))
    : displayFuel;
  const fuelAfter = fuelStillRequired !== null && fuelStillRequired !== undefined
    ? ship.fuel - Number(fuelStillRequired)
    : null;
  const needsReturn = isInLocalZone && !activeTrip;
  const cannotAfford = displayFuel !== null && displayFuel !== undefined && fuelAfter !== null && fuelAfter < 0;

  const nowLabel = activeTrip
    ? `En tránsito · ${formatDuration(Math.max(0, (new Date(activeTrip.arrives_at).getTime() - now) / 1000))}`
    : null;
  const actionLabel = activeTrip
    ? isReturning ? "Regresando" : "En ruta"
    : returningInterplanetaryTravel
      ? "Regresando…"
      : startingInterplanetaryTravel
        ? "Despegando…"
        : needsReturn
          ? "Regresar"
          : "Despegar";
  const actionDisabled = Boolean(
    activeTrip
    || startingInterplanetaryTravel
    || returningInterplanetaryTravel
    || (needsReturn && (!interplanetaryTravel || cannotAfford))
    || (!needsReturn && (!selection || previewDurationSeconds === null || previewFuel === null || cannotAfford))
  );

  return (
    <div className="hangar-view hangar-zones-view">
      <div className="hangar-view-heading">
        <span className="hangar-view-heading__icon"><Orbit size={14} /></span>
        <div>
          <strong>Espacio entre planetas</strong>
        </div>
      </div>

      <div className="hangar-zone-shell">
        <div className="hangar-zone-sequence">
          {hasInnerNeighbor ? (
            <ZoneEndpoint kind="planet" name={innerNeighbor?.name ?? "—"} />
          ) : (
            <ZoneEndpoint kind="planet" name={currentPlanet?.name ?? "—"} current />
          )}
          <ZoneBand
            side="inner"
            selection={selection}
            onSelectCell={setSelection}
            nearPlanetAt={hasInnerNeighbor ? "end" : "start"}
            disabled={isLocked}
          />
          {hasInnerNeighbor ? (
            <ZoneEndpoint kind="planet" name={currentPlanet?.name ?? "—"} current />
          ) : (
            <ZoneEndpoint kind="sun" name="Sol" />
          )}
          {hasInnerNeighbor ? (
            <>
              <ZoneBand
                side="outer"
                selection={selection}
                onSelectCell={setSelection}
                nearPlanetAt="start"
                disabled={isLocked}
              />
              {hasOuterNeighbor ? (
                <ZoneEndpoint kind="planet" name={outerNeighbor?.name ?? "—"} />
              ) : (
                <ZoneEndpoint kind="galaxy" name="Sistema intergaláctico" />
              )}
            </>
          ) : null}
        </div>
      </div>

      <section className="hangar-travel-card hangar-travel-footer hangar-zone-travel-footer" aria-label="Viaje interplanetario">
        <p className="port-eyebrow hangar-travel-footer__heading">
          Destino: <strong>{selection?.coordinate ?? "—"}</strong>
          {activeTrip ? <span>{nowLabel}</span> : null}
        </p>

        <div className="hangar-travel-footer__body">
          <div className="hangar-travel-stats">
            <StatLine
              label="Distancia"
              value={displayDistance !== null && displayDistance !== undefined
                ? `${Number(displayDistance).toFixed(2)} u`
                : "—"}
            />
            <StatLine
              label="Tiempo"
              value={displayDuration !== null && displayDuration !== undefined
                ? formatDuration(displayDuration)
                : "—"}
            />
            <StatLine
              label={activeTrip ? "Combustible consumido" : "Consumo previsto"}
              value={activeTrip
                ? `${Number(activeTrip.fuel_consumed).toFixed(2)} / ${Number(activeTrip.fuel_cost).toFixed(2)} u`
                : displayFuel !== null && displayFuel !== undefined
                  ? `${Number(displayFuel).toFixed(2)} u`
                  : "—"}
            />
            <StatLine
              label="Al llegar"
              value={fuelAfter !== null ? `${Math.max(0, fuelAfter).toFixed(2)} u` : "—"}
            />
          </div>
          <button
            type="button"
            className="hangar-confirm-button"
            disabled={actionDisabled}
            onClick={() => {
              if (needsReturn) onReturnInterplanetaryTravel();
              else if (selection) onStartInterplanetaryTravel(selection.side, selection.coordinate);
            }}
          >
            {actionLabel}
          </button>
        </div>

        {cannotAfford ? (
          <p className="hangar-travel-warning">Combustible insuficiente para este desplazamiento.</p>
        ) : null}
        {isInLocalZone && interplanetaryTravel?.status === "out_of_fuel" ? (
          <p className="hangar-travel-warning">Sin combustible. La nave permanece en el espacio interplanetario.</p>
        ) : null}
        {travelError ? <p className="hangar-travel-error" role="alert">{travelError}</p> : null}
      </section>
    </div>
  );
}

export function HangarPanel(props: HangarPanelProps) {
  const currentPlanetName = getPlanetName(props.planets, props.ship.planet_number);
  const content = props.activeTravel
    ? <TransitView {...props} />
    : props.view === "zones"
      ? (
        <InterplanetaryZonesView
          ship={props.ship}
          system={props.system}
          planets={props.planets}
          travelConfig={props.travelConfig}
          interplanetaryTravel={props.interplanetaryTravel}
          now={props.now}
          startingInterplanetaryTravel={props.startingInterplanetaryTravel}
          returningInterplanetaryTravel={props.returningInterplanetaryTravel}
          travelError={props.travelError}
          onStartInterplanetaryTravel={props.onStartInterplanetaryTravel}
          onReturnInterplanetaryTravel={props.onReturnInterplanetaryTravel}
        />
      )
      : <PlanetaryTravelView {...props} />;

  return (
    <div className="hangar-panel-shell">
      <HangarHeader
        planetName={currentPlanetName}
        systemCoordinate={props.systemCoordinate}
        view={props.view}
        disabled={Boolean(
          props.activeTravel
          || props.interplanetaryTravel?.completed_at === null
          || (props.interplanetaryTravel?.direction === "outbound" && props.interplanetaryTravel?.completed_at !== null)
          || props.ship.local_zone_trip_id
        )}
        onToggleView={props.onToggleView}
      />
      <div className="hangar-panel-content">{content}</div>
    </div>
  );
}
