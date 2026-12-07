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

type TrackMarker = {
  planet: Planet;
  phase: number;
};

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
  const markers: TrackMarker[] = planets.map((planet) => ({
    planet,
    phase: getOrbitalPosition(planet, elapsedUnits).phase,
  }));

  let transitPosition: number | null = null;
  if (transit) {
    const origin = planets.find((planet) => planet.planet_number === transit.origin_planet);
    const destination = planets.find((planet) => planet.planet_number === transit.destination_planet);

    if (origin && destination) {
      const epoch = new Date(system.orbit_epoch).getTime();
      const unitSeconds = transit.orbital_time_unit_seconds;
      const departureUnits = Math.max(0, (new Date(transit.departed_at).getTime() - epoch) / 1000 / unitSeconds);
      const arrivalUnits = Math.max(0, (new Date(transit.arrives_at).getTime() - epoch) / 1000 / unitSeconds);
      const start = getOrbitalPosition(origin, departureUnits).phase * 100;
      const end = getOrbitalPosition(destination, arrivalUnits).phase * 100;
      const totalMs = new Date(transit.arrives_at).getTime() - new Date(transit.departed_at).getTime();
      const progress = totalMs <= 0
        ? 1
        : Math.max(0, Math.min(1, (now - new Date(transit.departed_at).getTime()) / totalMs));
      transitPosition = start + (end - start) * progress;
    }
  }

  return (
    <div
      className={"hangar-orbit-map hangar-orbit-map--line" + (transit ? " is-transit" : "")}
      aria-label="Línea de fases orbitales del sistema solar"
    >
      <div className="hangar-orbit-map__direction hangar-orbit-map__direction--inner">
        <span>Interior</span>
      </div>
      <div className="hangar-orbit-map__direction hangar-orbit-map__direction--outer">
        <span>Exterior</span>
      </div>

      <div className="hangar-orbit-track">
        <div className="hangar-orbit-track__line" />

        {markers.map(({ planet, phase }) => {
          const isSelected = planet.planet_number === selectedPlanet;
          const isCurrent = planet.planet_number === currentPlanet;
          const lane = planet.planet_number % 2 === 0 ? "below" : "above";
          const nearEdge = phase < 0.035 ? phase / 0.035 : phase > 0.965 ? (1 - phase) / 0.035 : 1;

          return (
            <div
              className={"hangar-orbit-marker-wrap hangar-orbit-marker-wrap--" + lane}
              key={planet.planet_number}
              style={{ left: (phase * 100) + "%", opacity: nearEdge }}
            >
              <button
                type="button"
                className={
                  "hangar-orbit-marker" +
                  (isCurrent ? " is-current" : "") +
                  (isSelected ? " is-selected" : "")
                }
                aria-label={"Planeta " + planet.planet_number + (isCurrent ? ", ubicación actual" : "")}
                aria-pressed={isSelected}
                title={"Planeta " + planet.planet_number}
                disabled={!onSelectPlanet || isCurrent || Boolean(transit)}
                onClick={() => onSelectPlanet?.(planet.planet_number)}
              >
                {planet.planet_number}
              </button>
            </div>
          );
        })}

        {markers.map(({ planet, phase }) => {
          if (phase >= 0.035) return null;
          const isCurrent = planet.planet_number === currentPlanet;
          const isSelected = planet.planet_number === selectedPlanet;
          const opacity = 1 - phase / 0.035;
          return (
            <div
              className="hangar-orbit-marker-wrap hangar-orbit-marker-wrap--ghost"
              key={"outer-" + planet.planet_number}
              style={{ left: (100 - ((0.035 - phase) / 0.035) * 3.5) + "%", opacity }}
              aria-hidden="true"
            >
              <span className={
                "hangar-orbit-marker__ghost" +
                (isCurrent ? " is-current" : "") +
                (isSelected ? " is-selected" : "")
              }>
                {planet.planet_number}
              </span>
            </div>
          );
        })}

        {markers.map(({ planet, phase }) => {
          if (phase <= 0.965) return null;
          const isCurrent = planet.planet_number === currentPlanet;
          const isSelected = planet.planet_number === selectedPlanet;
          const opacity = 1 - (1 - phase) / 0.035;
          return (
            <div
              className="hangar-orbit-marker-wrap hangar-orbit-marker-wrap--ghost"
              key={"inner-" + planet.planet_number}
              style={{ left: (((phase - 0.965) / 0.035) * 3.5) + "%", opacity }}
              aria-hidden="true"
            >
              <span className={
                "hangar-orbit-marker__ghost" +
                (isCurrent ? " is-current" : "") +
                (isSelected ? " is-selected" : "")
              }>
                {planet.planet_number}
              </span>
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

function StatLine({ label, value }: { label: string; value: string }) {
  return (
    <div className="hangar-travel-stat">
      <span>{label}</span>
      <strong>{value}</strong>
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

  const orbitalClockReady = Boolean(
    travelConfig?.orbital_time_unit_seconds && travelConfig.orbital_time_unit_seconds > 0,
  );
  const shipSpeedReady = Boolean(travelConfig?.ship_speed && travelConfig.ship_speed > 0);
  const fuelRateReady = Boolean(travelConfig?.fuel_per_distance && travelConfig.fuel_per_distance > 0);
  const travelRulesReady = orbitalClockReady && shipSpeedReady && fuelRateReady;
  const orbitalTimeUnit = travelConfig?.orbital_time_unit_seconds ?? null;
  const elapsedUnits = orbitalClockReady && orbitalTimeUnit
    ? elapsedOrbitalUnits(now, system, orbitalTimeUnit)
    : 0;

  const origin = planets.find((planet) => planet.planet_number === ship.planet_number) ?? null;
  const destination = planets.find((planet) => planet.planet_number === selectedPlanet) ?? null;
  const distance = orbitalClockReady && origin && destination
    ? getOrbitalDistance(origin, destination, elapsedUnits)
    : null;
  const durationSeconds = distance !== null && shipSpeedReady && orbitalTimeUnit
    ? distance / travelConfig!.ship_speed! * orbitalTimeUnit
    : null;
  const requiredFuel = distance !== null && fuelRateReady
    ? Math.ceil(distance * travelConfig!.fuel_per_distance!)
    : null;
  const fuelAfter = requiredFuel !== null ? ship.fuel - requiredFuel : null;
  const hasEnoughFuel = fuelAfter !== null && fuelAfter >= 0;
  const missingParameters = [
    !orbitalClockReady ? "escala temporal orbital" : null,
    !shipSpeedReady ? "velocidad de la nave" : null,
    !fuelRateReady ? "consumo de combustible" : null,
  ].filter((value): value is string => value !== null);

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
              <strong>Sistema solar</strong>
              <span>Vista cenital</span>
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
              <span>Se muestra la fase inicial. Falta configurar la escala temporal orbital para resolver las posiciones actuales.</span>
            </div>
          ) : (
            <p className="hangar-map-hint">Selecciona un planeta para calcular el viaje.</p>
          )}
        </section>

        <aside className="hangar-travel-card" aria-label="Estimación del viaje">
          <p className="port-eyebrow">Destino</p>
          {destination ? (
            <h2>Planeta {destination.planet_number}</h2>
          ) : (
            <h2>Sin destino</h2>
          )}
          {!destination ? (
            <p className="hangar-travel-empty">Selecciona uno de los planetas del mapa. Tu nave está en el planeta {ship.planet_number}.</p>
          ) : null}

          {destination && distance !== null ? (
            <div className="hangar-travel-stats">
              <StatLine label="Distancia" value={`${distance.toFixed(2)} u`} />
              <StatLine label="Tiempo" value={durationSeconds !== null ? formatDuration(durationSeconds) : "Por configurar"} />
              <StatLine label="Combustible" value={requiredFuel !== null ? `${requiredFuel} u` : "Por configurar"} />
              <StatLine label="Restante" value={fuelAfter !== null ? `${fuelAfter} u` : "Por configurar"} />
            </div>
          ) : null}

          {destination && !travelRulesReady ? (
            <div className="hangar-travel-warning">
              <AlertTriangle size={14} />
              <span>No se puede estimar el viaje hasta definir {missingParameters.join(", ")}.</span>
            </div>
          ) : null}

          {destination && requiredFuel !== null && !hasEnoughFuel ? (
            <p className="hangar-travel-warning">
              Combustible insuficiente. Faltan {Math.abs(fuelAfter ?? 0)} unidades.
            </p>
          ) : null}

          {destination && travelRulesReady && hasEnoughFuel ? (
            <p className="hangar-travel-explanation">El destino se calcula en su posición de llegada. No se persigue durante el trayecto.</p>
          ) : null}

          {travelError ? <p className="hangar-travel-error" role="alert">{travelError}</p> : null}

          <button
            type="button"
            className="hangar-confirm-button"
            disabled={!destination || !travelRulesReady || durationSeconds === null || requiredFuel === null || fuelAfter === null || !hasEnoughFuel || starting}
            onClick={() => destination && onStartTravel(destination.planet_number)}
          >
            {starting ? "Calculando…" : "Confirmar viaje"}
          </button>
          <span className="hangar-travel-footnote">La nave permanece en el origen hasta la llegada.</span>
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
