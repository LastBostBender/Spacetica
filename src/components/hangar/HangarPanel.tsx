import { useEffect, useState } from "react";
import { AlertTriangle, Clock3, MapPin, Orbit } from "lucide-react";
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
                  />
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
                    <span className={markerClass + " hangar-orbit-marker__ghost"} />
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
                    <span className={markerClass + " hangar-orbit-marker__ghost"}>
                      {planet.planet_number}
                    </span>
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
                  />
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
            />
          </div>
        ) : null}
      </div>

      <div className="hangar-orbit-map__legend">
        <span><i className="is-origin" /> Nave</span>
        <span><i className="is-destination" /> Destino</span>
        <span>Fase orbital</span>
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
  const currentPlanetName = getPlanetName(planets, ship.planet_number);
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
      <div className="hangar-location-strip">
        <div>
          <p className="port-eyebrow">
            {shipIsInSpace ? "Hangar / Nave detenida en espacio" : "Hangar / Nave atracada"}
          </p>
          <strong>{system.name}</strong>
          <span>
            {shipIsInSpace
              ? `Posición libre · referencia ${currentPlanetName} · ${ship.name}`
              : `${currentPlanetName} · ${ship.name}`}
          </span>
        </div>
        <MapPin size={17} aria-hidden="true" />
      </div>

      <div className="hangar-orbital-layout">
        <section className="hangar-orbit-column">
          <div className="hangar-view-heading">
            <span className="hangar-view-heading__icon"><Orbit size={14} /></span>
            <div>
              <strong>Fases orbitales</strong>
              <span>{planets.length} segmentos independientes · Interior → exterior</span>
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

        <aside className="hangar-travel-card" aria-label="Confirmación del viaje">
          <p className="port-eyebrow">{shipIsInSpace ? "Nuevo rumbo" : "Destino"}</p>
          <h2>{destination?.name ?? "—"}</h2>

          <div className="hangar-travel-stats">
            <StatLine label="Distancia" value={distance !== null ? distance.toFixed(2) + " u" : "—"} />
            <StatLine label="Tiempo" value={durationSeconds !== null ? formatDuration(durationSeconds) : "—"} />
            <StatLine label="Consumo previsto" value={requiredFuel !== null ? requiredFuel.toFixed(2) + " u" : "—"} />
            <StatLine label="Al llegar" value={fuelAfter !== null ? Math.max(0, fuelAfter).toFixed(2) + " u" : "—"} />
          </div>

          {!destination ? (
            <p className="hangar-travel-empty">
              {shipIsInSpace ? "Selecciona un nuevo rumbo." : "Selecciona un destino."}
            </p>
          ) : null}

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

          <button
            type="button"
            className="hangar-confirm-button"
            disabled={!destination || distance === null || durationSeconds === null || requiredFuel === null || fuelAfter === null || !hasEnoughFuel || starting}
            onClick={() => destination && onStartTravel(destination.planet_number)}
          >
            {starting ? "…" : shipIsInSpace ? "Fijar nuevo rumbo" : "Confirmar"}
          </button>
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
  const departure = new Date(activeTravel.departed_at).getTime();
  const arrival = new Date(activeTravel.arrives_at).getTime();
  const totalDuration = Math.max(0, arrival - departure);
  const progress = totalDuration === 0 ? 1 : Math.max(0, Math.min(1, (now - departure) / totalDuration));
  const remainingSeconds = Math.max(0, (arrival - now) / 1000);
  const originName = getPlanetName(planets, activeTravel.origin_planet);
  const destinationName = getPlanetName(planets, activeTravel.destination_planet);

  return (
    <div className="hangar-view hangar-transit-view">
      <div className="hangar-location-strip">
        <div>
          <p className="port-eyebrow">Hangar / Tránsito activo</p>
          <strong>{system.name}</strong>
          <span>{originName} → {destinationName}</span>
        </div>
        <Orbit size={17} aria-hidden="true" />
      </div>

      <div className="hangar-orbital-layout">
        <section className="hangar-orbit-column">
          <div className="hangar-view-heading">
            <span className="hangar-view-heading__icon"><Orbit size={14} /></span>
            <div>
              <strong>Trayectoria</strong>
              <span>Destino fijado al confirmar</span>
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
          <p className="hangar-map-hint">Puedes detener la nave en cualquier punto y fijar otro rumbo.</p>
        </section>

        <section className="hangar-travel-card hangar-transit-card" aria-label="Estado del tránsito">
          <p className="port-eyebrow">Nave en tránsito</p>
          <h2>{originName} <span>→</span> {destinationName}</h2>
          <div className="hangar-transit-time">
            <Clock3 size={15} />
            <strong>{formatDuration(remainingSeconds)}</strong>
            <span>restantes</span>
          </div>
          <div
            className="hangar-progress"
            role="progressbar"
            aria-label="Progreso del viaje"
            aria-valuemin={0}
            aria-valuemax={100}
            aria-valuenow={Math.round(progress * 100)}
          >
            <span style={{ width: `${progress * 100}%` }} />
          </div>
          <div className="hangar-transit-progress-label">
            <span>Salida</span>
            <strong>{Math.round(progress * 100)} %</strong>
            <span>Llegada</span>
          </div>
          <StatLine label="Distancia" value={`${Number(activeTravel.distance).toFixed(2)} u`} />
          <StatLine label="Combustible consumido" value={`${Number(activeTravel.fuel_consumed).toFixed(2)} u`} />
          <StatLine label="Consumo total previsto" value={`${Number(activeTravel.fuel_cost).toFixed(2)} u`} />
          <StatLine label="Combustible a bordo" value={`${Number(ship.fuel).toFixed(2)} u`} />
          <p className="hangar-transit-note">El combustible se descuenta gradualmente en el servidor. Detener la nave conserva el saldo no consumido.</p>
          <button
            type="button"
            className="hangar-stop-button"
            disabled={stopping}
            onClick={onStopTravel}
          >
            {stopping ? "Deteniendo…" : "Detener nave"}
          </button>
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
      <div className="hangar-location-strip">
        <div>
          <p className="port-eyebrow">Hangar / Espacio local</p>
          <strong>{system.name}</strong>
          <span>{currentPlanetName} · Gradilla de referencia</span>
        </div>
        <MapPin size={17} aria-hidden="true" />
      </div>

      <div className="hangar-zone-intro">
        <h2>Espacio entre planetas</h2>
        <p>Las celdas identifican zonas compartidas. El movimiento local es continuo; no son puntos de desplazamiento ni rutas de viaje orbital.</p>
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

      <div className="hangar-zone-footnote">
        {hasInnerNeighbor && hasOuterNeighbor
          ? "Las seis filas de cada banda coinciden con las seis filas de la banda opuesta del planeta adyacente."
          : "En el extremo del sistema solo existe la mitad de la gradilla orientada hacia el interior."}
      </div>
    </div>
  );
}

export function HangarPanel(props: HangarPanelProps) {
  if (props.activeTravel) {
    return <TransitView {...props} />;
  }

  if (props.view === "zones") {
    return <InterplanetaryZonesView ship={props.ship} system={props.system} planets={props.planets} />;
  }

  return <PlanetaryTravelView {...props} />;
}
