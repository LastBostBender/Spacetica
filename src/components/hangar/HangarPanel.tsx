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
  travelError: string | null;
  onStartTravel: (destinationPlanet: number) => void;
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

function PlanetaryMap({
  planets,
  elapsedUnits,
  currentPlanet,
  selectedPlanet,
  transit,
  system,
  now,
  onSelectPlanet,
}: {
  planets: Planet[];
  elapsedUnits: number;
  currentPlanet: number;
  selectedPlanet: number | null;
  transit: PlanetaryTravel | null;
  system: System;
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

  const trackPosition = (planetNumber: number, phase: number): number => {
    const segmentIndex = orderedPlanets.findIndex(
      (planet) => planet.planet_number === planetNumber,
    );
    if (segmentIndex < 0 || orderedPlanets.length === 0) return 0;
    return ((segmentIndex + phase) / orderedPlanets.length) * 100;
  };

  let transitPosition: number | null = null;
  if (transit) {
    const origin = orderedPlanets.find(
      (planet) => planet.planet_number === transit.origin_planet,
    );
    const destination = orderedPlanets.find(
      (planet) => planet.planet_number === transit.destination_planet,
    );

    if (origin && destination) {
      const epoch = new Date(system.orbit_epoch).getTime();
      const unitSeconds = transit.orbital_time_unit_seconds;
      const departureUnits = Math.max(
        0,
        (new Date(transit.departed_at).getTime() - epoch) / 1000 / unitSeconds,
      );
      const arrivalUnits = Math.max(
        0,
        (new Date(transit.arrives_at).getTime() - epoch) / 1000 / unitSeconds,
      );
      const start = trackPosition(
        origin.planet_number,
        getOrbitalPosition(origin, departureUnits).phase,
      );
      const end = trackPosition(
        destination.planet_number,
        getOrbitalPosition(destination, arrivalUnits).phase,
      );
      const totalMs =
        new Date(transit.arrives_at).getTime() -
        new Date(transit.departed_at).getTime();
      const progress =
        totalMs <= 0
          ? 1
          : Math.max(
              0,
              Math.min(
                1,
                (now - new Date(transit.departed_at).getTime()) / totalMs,
              ),
            );
      transitPosition = start + (end - start) * progress;
    }
  }

  return (
    <div
      className={"hangar-orbit-map hangar-orbit-map--line" + (transit ? " is-transit" : "")}
      aria-label="Segmentos de fase orbital del sistema solar"
    >
      <div className="hangar-orbit-map__direction hangar-orbit-map__direction--inner">
        <span>Interior</span>
      </div>
      <div className="hangar-orbit-map__direction hangar-orbit-map__direction--outer">
        <span>Exterior</span>
      </div>

      <div
        className="hangar-orbit-track"
        style={{
          gridTemplateColumns: `repeat(${Math.max(orderedPlanets.length, 1)}, minmax(0, 1fr))`,
        }}
      >
        <div className="hangar-orbit-track__line" aria-hidden="true" />

        {markers.map(({ planet, phase }, index) => {
          const isSelected = planet.planet_number === selectedPlanet;
          const isCurrent = planet.planet_number === currentPlanet;
          const lane = planet.planet_number % 2 === 0 ? "below" : "above";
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
          const markerWrapClass =
            "hangar-orbit-marker-wrap hangar-orbit-marker-wrap--" + lane;

          return (
            <div className="hangar-orbit-segment" key={planet.planet_number}>
              <div
                className={markerWrapClass}
                style={{
                  left: phase * 100 + "%",
                  opacity: primaryOpacity * (transit ? 0.22 : 1),
                }}
              >
                <button
                  type="button"
                  className={markerClass}
                  aria-label={
                    "Planeta " +
                    planet.planet_number +
                    (isCurrent ? ", ubicación actual" : "")
                  }
                  aria-pressed={isSelected}
                  title={"Segmento del planeta " + planet.planet_number}
                  disabled={!onSelectPlanet || isCurrent || Boolean(transit)}
                  onClick={() => onSelectPlanet?.(planet.planet_number)}
                >
                  {planet.planet_number}
                </button>
              </div>

              {phase < 0.035 ? (
                <div
                  className={
                    "hangar-orbit-marker-wrap hangar-orbit-marker-wrap--ghost hangar-orbit-marker-wrap--" +
                    lane
                  }
                  style={{
                    left: "96.5%",
                    opacity: (1 - phase / 0.035) * (transit ? 0.22 : 1),
                  }}
                  aria-hidden="true"
                >
                  <span className={markerClass + " hangar-orbit-marker__ghost"}>{planet.planet_number}</span>
                </div>
              ) : null}

              {phase > 0.965 ? (
                <div
                  className={
                    "hangar-orbit-marker-wrap hangar-orbit-marker-wrap--ghost hangar-orbit-marker-wrap--" +
                    lane
                  }
                  style={{
                    left: "3.5%",
                    opacity: (1 - (1 - phase) / 0.035) * (transit ? 0.22 : 1),
                  }}
                  aria-hidden="true"
                >
                  <span className={markerClass + " hangar-orbit-marker__ghost"}>{planet.planet_number}</span>
                </div>
              ) : null}
            </div>
          );
        })}

        {transitPosition !== null ? (
          <div
            className="hangar-orbit-track__ship"
            style={{ left: transitPosition + "%" }}
            title="Nave en tránsito"
            aria-label="Nave en tránsito"
          />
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
}: Omit<HangarPanelProps, "view">) {
  const [selectedPlanet, setSelectedPlanet] = useState<number | null>(null);

  useEffect(() => {
    setSelectedPlanet(null);
  }, [ship.planet_number, activeTravel?.id]);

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
  const distance = orbitalClockReady && origin && destination
    ? Math.round(getOrbitalDistance(origin, destination, elapsedUnits) * 100_000_000) / 100_000_000
    : null;
  const durationSeconds = distance !== null && shipSpeedReady && orbitalTimeUnit && shipSpeed
    ? distance / shipSpeed * orbitalTimeUnit
    : null;
  const requiredFuel = distance !== null && fuelRateReady && fuelRate
    ? Math.ceil(distance * fuelRate - 0.00000001)
    : null;
  const fuelAfter = requiredFuel !== null ? ship.fuel - requiredFuel : null;
  const hasEnoughFuel = fuelAfter !== null && fuelAfter >= 0;

  return (
    <div className="hangar-view hangar-orbital-view">
      <div className="hangar-location-strip">
        <div>
          <p className="port-eyebrow">Hangar / Nave atracada</p>
          <strong>{system.name}</strong>
          <span>Planeta {ship.planet_number} · {ship.name}</span>
        </div>
        <MapPin size={17} aria-hidden="true" />
      </div>

      <div className="hangar-orbital-layout">
        <section className="hangar-orbit-column">
          <div className="hangar-view-heading">
            <span className="hangar-view-heading__icon"><Orbit size={14} /></span>
            <div>
              <strong>Fase orbital</strong>
              <span>Interior → exterior</span>
            </div>
          </div>

          <PlanetaryMap
            planets={planets}
            elapsedUnits={elapsedUnits}
            currentPlanet={ship.planet_number}
            selectedPlanet={selectedPlanet}
            transit={null}
            system={system}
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
          <p className="port-eyebrow">Destino</p>
          <h2>{destination ? "P" + destination.planet_number : "—"}</h2>

          <div className="hangar-travel-stats">
            <StatLine label="Distancia" value={distance !== null ? distance.toFixed(2) + " u" : "—"} />
            <StatLine label="Tiempo" value={durationSeconds !== null ? formatDuration(durationSeconds) : "—"} />
            <StatLine label="Combustible" value={requiredFuel !== null ? requiredFuel + " u" : "Pendiente"} />
            <StatLine label="Restante" value={fuelAfter !== null ? fuelAfter + " u" : "—"} />
          </div>

          {!destination ? (
            <p className="hangar-travel-empty">Selecciona planeta.</p>
          ) : null}

          {destination && !shipSpeedReady ? (
            <p className="hangar-travel-warning">Falta configurar la velocidad de la nave.</p>
          ) : null}

          {destination && !fuelRateReady ? (
            <p className="hangar-travel-warning">Falta definir el consumo de combustible por distancia.</p>
          ) : null}

          {destination && fuelAfter !== null && !hasEnoughFuel ? (
            <p className="hangar-travel-warning">Combustible insuficiente: faltan {Math.abs(fuelAfter)} u.</p>
          ) : null}

          {travelError ? <p className="hangar-travel-error" role="alert">{travelError}</p> : null}

          <button
            type="button"
            className="hangar-confirm-button"
            disabled={!destination || distance === null || durationSeconds === null || requiredFuel === null || fuelAfter === null || !hasEnoughFuel || starting}
            onClick={() => destination && onStartTravel(destination.planet_number)}
          >
            {starting ? "…" : "Confirmar"}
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
}: Omit<HangarPanelProps, "view" | "starting" | "travelError" | "onStartTravel">) {
  if (!activeTravel) return null;

  const orbitalTimeUnit = travelConfig?.orbital_time_unit_seconds ?? activeTravel.orbital_time_unit_seconds;
  const elapsedUnits = elapsedOrbitalUnits(now, system, orbitalTimeUnit);
  const departure = new Date(activeTravel.departed_at).getTime();
  const arrival = new Date(activeTravel.arrives_at).getTime();
  const totalDuration = Math.max(0, arrival - departure);
  const progress = totalDuration === 0 ? 1 : Math.max(0, Math.min(1, (now - departure) / totalDuration));
  const remainingSeconds = Math.max(0, (arrival - now) / 1000);

  return (
    <div className="hangar-view hangar-transit-view">
      <div className="hangar-location-strip">
        <div>
          <p className="port-eyebrow">Hangar / Tránsito activo</p>
          <strong>{system.name}</strong>
          <span>Planeta {activeTravel.origin_planet} → Planeta {activeTravel.destination_planet}</span>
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
            currentPlanet={ship.planet_number}
            selectedPlanet={null}
            transit={activeTravel}
            system={system}
            now={now}
          />
          <p className="hangar-map-hint">El mapa orbital está atenuado durante el tránsito.</p>
        </section>

        <section className="hangar-travel-card hangar-transit-card" aria-label="Estado del tránsito">
          <p className="port-eyebrow">Nave en tránsito</p>
          <h2>P{activeTravel.origin_planet} <span>→</span> P{activeTravel.destination_planet}</h2>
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
          <StatLine label="Combustible usado" value={`${activeTravel.fuel_cost} u`} />
          <p className="hangar-transit-note">El viaje continúa en el servidor. Puedes cerrar esta ventana; al volver, se resolverá cualquier llegada pendiente y se abrirá el puerto de destino.</p>
        </section>
      </div>
    </div>
  );
}

function ZoneBand({
  title,
  planetA,
  planetB,
}: {
  title: string;
  planetA: number;
  planetB: number;
}) {
  return (
    <section className="hangar-zone-band">
      <div className="hangar-zone-band__heading">
        <strong>{title}</strong>
        <span>P{planetA} ↔ P{planetB}</span>
      </div>
      <div className="hangar-zone-grid" aria-label={`Seis columnas por seis filas compartidas entre planetas ${planetA} y ${planetB}`}>
        {Array.from({ length: 6 }, (_, row) =>
          Array.from({ length: 6 }, (_, column) => (
            <div
              className="hangar-zone-cell"
              key={`${row}-${column}`}
              title={`Zona ${String.fromCharCode(65 + column)}${String(row + 1).padStart(2, "0")} · P${planetA} ↔ P${planetB}`}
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
}: {
  ship: Ship;
  system: System;
}) {
  const hasInnerNeighbor = ship.planet_number > 1;
  const hasOuterNeighbor = ship.planet_number < system.planet_count;

  return (
    <div className="hangar-view hangar-zones-view">
      <div className="hangar-location-strip">
        <div>
          <p className="port-eyebrow">Hangar / Espacio local</p>
          <strong>{system.name}</strong>
          <span>Planeta {ship.planet_number} · Gradilla de referencia</span>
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
          />
        ) : null}

        <div className="hangar-zone-planet">
          <span />
          <strong>Planeta {ship.planet_number}</strong>
          <span />
        </div>

        {hasOuterNeighbor ? (
          <ZoneBand
            title="Zona hacia el planeta exterior"
            planetA={ship.planet_number}
            planetB={ship.planet_number + 1}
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
    return <InterplanetaryZonesView ship={props.ship} system={props.system} />;
  }

  return <PlanetaryTravelView {...props} />;
}
