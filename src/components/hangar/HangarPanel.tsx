import { useEffect, useState } from "react";
import { AlertTriangle, ClockFading, Droplets, Earth, Fuel, LandPlot, Orbit, Rocket, RouteArrowRight, Satellite, Siren, Sparkles, Sun, Utensils } from "lucide-react";
import type { LucideIcon, LucideProps } from "lucide-react";
import { ModuleHeader } from "../ModuleHeader";
import {
  getOrbitalDistance,
  getOrbitalPosition,
} from "../../lib/orbits";
import type { Planet, Ship, System, Tables } from "../../types/database";
import { formatFuelQuantity } from "../../lib/shipResources";
import { formatDisplayNumber } from "../../lib/numberFormat";
import { getZoneCellTravelTier, parseZoneCoordinate } from "../../lib/interplanetaryZones";
import type { ZonePoint } from "../../lib/interplanetaryZones";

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
  activeCrewCount: number | null;
  activeTravel: PlanetaryTravel | null;
  interplanetaryTravel: InterplanetaryTravel | null;
  now: number;
  driftStartedAt: string | null;
  recoveryWindow: boolean;
  driftCoordinate: string | null;
  driftReferencePlanetNumber: number | null;
  systemCoordinate: string;
  deployedProbeCoordinates: string[];
  rescueCoordinates: string[];
  onToggleView: () => void;
  starting: boolean;
  stopping: boolean;
  travelError: string | null;
  onStartTravel: (destinationPlanet: number) => void;
  onStopTravel: () => void;
  startingInterplanetaryTravel: boolean;
  returningInterplanetaryTravel: boolean;
  onStartInterplanetaryTravel: (coordinate: string) => void;
  onReturnInterplanetaryTravel: () => void;
};

function elapsedOrbitalUnits(at: number, system: System, secondsPerUnit: number): number {
  return Math.max(0, (at - new Date(system.orbit_epoch).getTime()) / 1000 / secondsPerUnit);
}

function localTravelSecondsPerDistance(config: TravelConfig | null): number | null {
  return config?.orbital_time_unit_seconds && config.orbital_time_unit_seconds > 0
    ? config.orbital_time_unit_seconds
    : null;
}

function estimateFoodConsumption(durationSeconds: number, activeCrewCount: number): number {
  return Math.ceil(2 * (durationSeconds / 60) * activeCrewCount + 1);
}

function estimateWaterConsumption(durationSeconds: number, activeCrewCount: number): number {
  const waterConsumptionMultiplier = 0.75;
  return 2 * (durationSeconds / 60) * activeCrewCount * waterConsumptionMultiplier
    + waterConsumptionMultiplier;
}

type ResourceUnit = "L" | "U";

function formatResourceAmount(amount: number, unit: ResourceUnit): string {
  return formatDisplayNumber(amount) + " " + unit;
}

function formatOrbitalDistance(distance: number): string {
  return formatDisplayNumber(distance) + " u.o.";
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

function formatCountdown(seconds: number): string {
  const total = Math.max(0, Math.ceil(seconds));
  const hours = Math.floor(total / 3600);
  const minutes = Math.floor((total % 3600) / 60);
  const remainingSeconds = total % 60;
  return [hours, minutes, remainingSeconds]
    .map((value) => String(value).padStart(2, "0"))
    .join(":");
}

function DriftCountdown({
  driftStartedAt,
  recoveryWindow,
  now,
  coordinate,
  planetName,
}: {
  driftStartedAt: string | null;
  recoveryWindow: boolean;
  now: number;
  coordinate: string | null;
  planetName: string;
}) {
  const strandedAt = driftStartedAt ? Date.parse(driftStartedAt) : Number.NaN;
  const remainingSeconds = Number.isFinite(strandedAt)
    ? Math.max(0, (strandedAt + 3 * 60 * 60 * 1000 - now) / 1000)
    : null;
  const countdown = remainingSeconds === null
    ? "--:--:--"
    : formatCountdown(remainingSeconds);
  const location = `A la deriva en ${coordinate ?? "espacio orbital"} de ${planetName}`;

  return (
    <div
      className="hangar-drift-countdown"
      role="status"
      aria-label={`${location}: ${countdown} ${recoveryWindow ? "hasta la activación de la misión de rescate" : "hasta el aterrizaje automático"}`}
    >
      <span className="hangar-drift-countdown__location">{location}</span>
      <div className="hangar-drift-countdown__timer">
        <ClockFading size={16} strokeWidth={1.7} aria-hidden="true" />
        <strong>{countdown}</strong>
      </div>
    </div>
  );
}

function NoFuelNotice() {
  return (
    <div className="hangar-no-fuel-notice" role="status">
      <Fuel size={18} strokeWidth={2} aria-hidden="true" />
      <strong>Sin combustible para despegar</strong>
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

function ResourceValue({
  icon: Icon,
  label,
  value,
}: {
  icon: LucideIcon;
  label: string;
  value: string;
}) {
  return (
    <div className="hangar-resource-value" title={label} aria-label={label + ": " + value}>
      <Icon size={14} strokeWidth={1.8} aria-hidden="true" />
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

function getPlanetVocationClass(vocation: Planet["vocation"] | null | undefined): string {
  switch (vocation) {
    case "agriculture":
    case "engineering":
    case "science":
    case "warfare":
    case "defense":
      return " hangar-planet-vocation--" + vocation;
    default:
      return "";
  }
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
  const TitleIcon = view === "planetary" ? Earth : LandPlot;
  const ActionIcon = view === "planetary" ? LandPlot : Earth;
  const title = view === "planetary"
    ? "Panel de navegación del sistema"
    : "Panel de navegación interplanetaria";
  const actionLabel = view === "planetary"
    ? "Mostrar navegación interplanetaria"
    : "Mostrar navegación del sistema";

  return (
    <ModuleHeader
      title={title}
      titleIcon={TitleIcon}
      planetName={planetName}
      systemCoordinate={systemCoordinate}
      actionIcon={ActionIcon}
      actionLabel={actionLabel}
      actionTitle={disabled ? "Disponible al finalizar el tránsito" : actionLabel}
      actionDisabled={disabled}
      actionPressed={view === "zones"}
      onAction={onToggleView}
    />
  );
}

export function PlanetGlyph({
  className,
  ...props
}: LucideProps) {
  return (
    <Earth
      className={className ?? "hangar-orbit-marker__icon"}
      aria-hidden="true"
      {...props}
    />
  );
}

function PlanetaryMap({
  planets,
  elapsedUnits,
  ship,
  selectedPlanet,
  transit,
  now,
  interplanetaryDriftCoordinate,
  onSelectPlanet,
}: {
  planets: Planet[];
  elapsedUnits: number;
  ship: Ship;
  selectedPlanet: number | null;
  transit: PlanetaryTravel | null;
  now: number;
  interplanetaryDriftCoordinate: string | null;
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
      const pausedMs = Math.max(0, Number(transit.fuel_paused_seconds ?? 0) * 1000);
      const isRefueling = transit.status === "refueling" && transit.refueling_started_at !== null;
      const completedPauseMs = isRefueling ? Math.max(0, pausedMs - 60_000) : pausedMs;
      const duration = Math.max(0, arrival - departure - pausedMs);
      const movementElapsed = isRefueling
        ? Date.parse(transit.refueling_started_at!) - departure - completedPauseMs
        : now - departure - pausedMs;
      const progress = duration <= 0
        ? 1
        : Math.max(0, Math.min(1, movementElapsed / duration));

      const anchorProgress = transit.refueling_progress;
      const hasInertialAnchor = anchorProgress !== null
        && anchorProgress !== undefined
        && transit.refueling_position_x !== null
        && transit.refueling_position_x !== undefined
        && transit.refueling_position_y !== null
        && transit.refueling_position_y !== undefined
        && progress >= anchorProgress;
      const routeSegmentProgress = hasInertialAnchor
        ? anchorProgress >= 1
          ? 1
          : Math.max(0, Math.min(1, (progress - anchorProgress) / (1 - anchorProgress)))
        : progress;
      const segmentStartPhase = hasInertialAnchor
        ? phaseFromCoordinates(
            Number(transit.refueling_position_x),
            Number(transit.refueling_position_y),
          )
        : startPhase;

      transitPosition = {
        phase: segmentStartPhase + (endPhase - segmentStartPhase) * routeSegmentProgress,
        row: ((originIndex + (destinationIndex - originIndex) * progress + 0.5)
          / Math.max(orderedPlanets.length, 1)) * 100,
      };
    }
  }

  const shipHasInterplanetaryPosition = Boolean(
    ship.local_zone_coordinate
    || (Number(ship.fuel) <= 0 && interplanetaryDriftCoordinate),
  );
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
            && ship.space_x === null
            && !shipHasInterplanetaryPosition;
          const primaryOpacity =
            phase < 0.035
              ? phase / 0.035
              : phase > 0.965
                ? (1 - phase) / 0.035
                : 1;
          const markerClass =
            "hangar-orbit-marker" +
            getPlanetVocationClass(planet.vocation) +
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

    </div>
  );
}

function PlanetaryTravelView({
  ship,
  system,
  planets,
  travelConfig,
  activeCrewCount,
  activeTravel,
  now,
  driftStartedAt,
  recoveryWindow,
  driftCoordinate,
  driftReferencePlanetNumber,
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
  const localTravelSeconds = localTravelSecondsPerDistance(travelConfig);
  const orbitalClockReady = Boolean(orbitalTimeUnit && orbitalTimeUnit > 0);
  const shipSpeed = travelConfig?.ship_speed ?? null;
  const shipSpeedReady = Boolean(shipSpeed && shipSpeed > 0);
  const fuelRate = travelConfig?.fuel_per_distance ?? null;
  const fuelRateReady = Boolean(fuelRate && fuelRate > 0);
  const elapsedUnits = orbitalClockReady && orbitalTimeUnit
    ? elapsedOrbitalUnits(now, system, orbitalTimeUnit)
    : 0;

  const originPlanetNumber = Number(ship.fuel) <= 0
    ? driftReferencePlanetNumber ?? ship.planet_number
    : ship.planet_number;
  const origin = planets.find((planet) => planet.planet_number === originPlanetNumber) ?? null;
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
  const durationSeconds = distance !== null && shipSpeedReady && localTravelSeconds && shipSpeed
    ? distance / shipSpeed * localTravelSeconds
    : null;
  const requiredFuel = distance !== null && fuelRateReady && fuelRate
    ? Math.round(distance * fuelRate * 100_000_000) / 100_000_000
    : null;
  const requiredFood = durationSeconds !== null && activeCrewCount !== null
    ? estimateFoodConsumption(durationSeconds, activeCrewCount)
    : null;
  const requiredWater = durationSeconds !== null && activeCrewCount !== null
    ? estimateWaterConsumption(durationSeconds, activeCrewCount)
    : null;
  const hasFoodToDepart = ship.food > 0;
  const hasWaterToDepart = ship.water > 0;
  const hasFuelToNavigate = Number(ship.fuel) > 0;
  const hasNoFuel = !hasFuelToNavigate;
  const isStranded = !activeTravel
    && hasNoFuel
    && Boolean(driftStartedAt)
    && (Boolean(driftCoordinate) || (ship.space_x !== null && ship.space_y !== null));
  const showNoFuelNotice = !activeTravel && hasNoFuel && !isStranded;

  return (
    <div className="hangar-view hangar-orbital-view">
      <div className="hangar-orbital-layout">
        <section className="hangar-orbit-column">
          <PlanetaryMap
            planets={planets}
            elapsedUnits={elapsedUnits}
            ship={ship}
            selectedPlanet={selectedPlanet}
            transit={null}
            now={now}
            interplanetaryDriftCoordinate={driftCoordinate}
            onSelectPlanet={setSelectedPlanet}
          />

          {!orbitalClockReady ? (
            <div className="hangar-config-note">
              <AlertTriangle size={13} />
              <span>Falta configurar el reloj orbital; se muestran las fases iniciales.</span>
            </div>
          ) : null}
        </section>

        <aside
          className="hangar-travel-card hangar-travel-footer"
          aria-label={isStranded ? "Estado de deriva" : showNoFuelNotice ? "Sin combustible" : "Confirmación del viaje"}
        >
          {isStranded ? (
            <div className="hangar-travel-footer__body hangar-drift-footer__body">
              <DriftCountdown
                driftStartedAt={driftStartedAt}
                recoveryWindow={recoveryWindow}
                now={now}
                coordinate={driftCoordinate}
                planetName={origin?.name ?? "Planeta"}
              />
            </div>
          ) : showNoFuelNotice ? (
            <div className="hangar-travel-footer__body hangar-no-fuel-footer__body">
              <NoFuelNotice />
            </div>
          ) : (
            <>
              <div className="port-eyebrow hangar-travel-footer__heading">
                <span className="hangar-travel-route">
                  <strong title={origin?.name ?? "—"}>{origin?.name ?? "—"}</strong>
                  <span aria-hidden="true">→</span>
                  <strong title={destination?.name ?? "—"}>{destination?.name ?? "—"}</strong>
                </span>
              </div>

              <div className="hangar-travel-footer__body">
                <div className="hangar-travel-metrics">
                  <div className="hangar-travel-metric">
                    <RouteArrowRight size={14} strokeWidth={1.8} aria-hidden="true" />
                    <span>{distance !== null ? formatOrbitalDistance(distance) : "—"}</span>
                  </div>
                  <div className="hangar-travel-metric hangar-travel-metric--right">
                    <ClockFading size={14} strokeWidth={1.8} aria-hidden="true" />
                    <span>{durationSeconds !== null ? formatDuration(durationSeconds) : "—"}</span>
                  </div>
                </div>

                <div className="hangar-resource-row" aria-label="Consumo estimado del viaje">
                  <ResourceValue
                    icon={Fuel}
                    label="Combustible previsto"
                    value={requiredFuel !== null ? formatFuelQuantity(requiredFuel) : "—"}
                  />
                  <ResourceValue
                    icon={Utensils}
                    label="Alimentos previstos"
                    value={requiredFood !== null ? formatResourceAmount(requiredFood, "U") : "—"}
                  />
                  <ResourceValue
                    icon={Droplets}
                    label="Agua prevista"
                    value={requiredWater !== null ? formatResourceAmount(requiredWater, "L") : "—"}
                  />
                </div>

                <button
                  type="button"
                  className="hangar-confirm-button"
                  disabled={!destination || distance === null || durationSeconds === null || requiredFuel === null || !hasFoodToDepart || !hasWaterToDepart || !hasFuelToNavigate || starting}
                  onClick={() => destination && onStartTravel(destination.planet_number)}
                >
                  {starting ? "…" : shipIsInSpace ? "Fijar nuevo rumbo" : "Despegar"}
                </button>
              </div>

              {destination && !shipSpeedReady ? (
                <p className="hangar-travel-warning">Falta configurar la velocidad de la nave.</p>
              ) : null}

              {destination && !fuelRateReady ? (
                <p className="hangar-travel-warning">Falta definir el consumo de combustible por distancia.</p>
              ) : null}

              {destination && !hasFoodToDepart ? (
                <p className="hangar-travel-warning">La reserva de alimentos está agotada. El viaje puede realizarse, pero el salario de la tripulación se duplicará mientras no haya alimentos.</p>
              ) : null}

              {destination && !hasWaterToDepart ? (
                <p className="hangar-travel-warning">No hay agua a bordo. No es posible iniciar el viaje.</p>
              ) : null}


              {travelError ? <p className="hangar-travel-error" role="alert">{travelError}</p> : null}
            </>
          )}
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
  travelError,
  onStopTravel,
}: Omit<HangarPanelProps, "view" | "starting" | "onStartTravel">) {
  const [confirmingStop, setConfirmingStop] = useState(false);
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
          <PlanetaryMap
            planets={planets}
            elapsedUnits={elapsedUnits}
            ship={ship}
            selectedPlanet={null}
            transit={activeTravel}
            now={now}
            interplanetaryDriftCoordinate={null}
          />
        </section>

        <section className="hangar-travel-card hangar-travel-footer hangar-transit-card" aria-label="Estado del tránsito">
          <div className="hangar-transit-footer__heading">
            <p className="port-eyebrow">
              Nave en tránsito: <strong>{originName} <span>→</span> {destinationName}</strong>
            </p>
            <div className="hangar-transit-time">
              <ClockFading size={15} />
              <strong>{formatDuration(remainingSeconds)}</strong>
            </div>
          </div>

          <div className="hangar-travel-footer__body">
            <div className="hangar-resource-row" aria-label="Reservas actuales de la nave">
              <ResourceValue
                icon={Fuel}
                label="Combustible a bordo"
                value={formatFuelQuantity(Number(ship.fuel))}
              />
              <ResourceValue
                icon={Utensils}
                label="Alimentos a bordo"
                value={formatResourceAmount(Number(ship.food), "U")}
              />
              <ResourceValue
                icon={Droplets}
                label="Agua a bordo"
                value={formatResourceAmount(Number(ship.water), "L")}
              />
            </div>
            {confirmingStop ? (
              <div className="hangar-stop-confirmation" role="group" aria-label="Confirmar detención de nave">
                <button
                  type="button"
                  className="hangar-stop-button hangar-stop-button--confirm"
                  disabled={stopping || activeTravel.status === "refueling"}
                  onClick={() => {
                    setConfirmingStop(false);
                    onStopTravel();
                  }}
                >
                  {activeTravel.status === "refueling"
                    ? "Repostando…"
                    : stopping ? "Deteniendo…" : "Confirmar detención"}
                </button>
                <button
                  type="button"
                  className="hangar-stop-cancel-button"
                  disabled={stopping}
                  onClick={() => setConfirmingStop(false)}
                >
                  Continuar viaje
                </button>
              </div>
            ) : (
              <button
                type="button"
                className="hangar-stop-button"
                disabled={stopping || activeTravel.status === "refueling"}
                onClick={() => setConfirmingStop(true)}
              >
                {activeTravel.status === "refueling" ? "Repostando…" : "Detener nave"}
              </button>
            )}
            {travelError ? <p className="hangar-travel-error" role="alert">{travelError}</p> : null}
          </div>

        </section>
      </div>
    </div>
  );
}

type ZoneSide = "inner" | "outer";

type ZoneCellSelection = ZonePoint & {
  steps: number;
  percentage: number;
};

function getZoneSide(row: number): ZoneSide {
  return row <= 6 ? "inner" : "outer";
}

type ZoneEndpointKind = "planet" | "sun" | "galaxy";

function ZoneEndpoint({
  label,
  kind,
  position,
  vocation,
}: {
  label: string;
  kind: ZoneEndpointKind;
  position: "inner" | "outer";
  vocation?: Planet["vocation"] | null;
}) {
  return (
    <div className={"hangar-zone-endpoint is-" + kind + " is-" + position + getPlanetVocationClass(vocation)}>
      <span className="hangar-zone-endpoint__glyph">
        {kind === "planet" ? (
          <PlanetGlyph size={20} strokeWidth={1.4} />
        ) : kind === "sun" ? (
          <Sun size={18} strokeWidth={1.35} />
        ) : (
          <Sparkles size={18} strokeWidth={1.35} />
        )}
      </span>
      <strong title={label}>{label}</strong>
      <span className="hangar-zone-endpoint__trace" aria-hidden="true" />
    </div>
  );
}

function GlobalZoneGrid({
  selection,
  currentCoordinate,
  deployedProbeCoordinates,
  rescueCoordinates,
  stranded,
  currentPoint,
  currentPlanetName,
  currentPlanetVocation,
  innerEndpoint,
  outerEndpoint,
  disabled,
  onSelectCell,
}: {
  selection: ZoneCellSelection | null;
  currentCoordinate: string | null;
  deployedProbeCoordinates: string[];
  rescueCoordinates: string[];
  stranded: boolean;
  currentPoint: ZonePoint | null;
  currentPlanetName: string;
  currentPlanetVocation: Planet["vocation"] | null;
  innerEndpoint: { label: string; kind: ZoneEndpointKind; vocation?: Planet["vocation"] | null };
  outerEndpoint: { label: string; kind: ZoneEndpointKind; vocation?: Planet["vocation"] | null };
  disabled: boolean;
  onSelectCell: (selection: ZoneCellSelection) => void;
}) {
  return (
    <div className="hangar-zone-world">
      <ZoneEndpoint {...innerEndpoint} position="inner" />
      <div
        className="hangar-zone-grid"
        role="group"
        aria-label="Coordenadas globales del espacio interplanetario"
      >
        {Array.from({ length: 12 }, (_, rowIndex) => {
          const row = rowIndex + 1;

          return Array.from({ length: 6 }, (_, column) => {
            const coordinate = String.fromCharCode(65 + column) + row;
            const tier = getZoneCellTravelTier(row, column + 1, currentPoint);
            const isSelected = selection?.coordinate === coordinate;
            const isCurrent = currentCoordinate === coordinate;
            const isStranded = stranded && isCurrent;
            const hasDeployedProbe = deployedProbeCoordinates.includes(coordinate);
            const hasRescueTarget = rescueCoordinates.includes(coordinate);

            return (
              <button
                type="button"
                className={
                  "hangar-zone-cell"
                  + (isSelected ? " is-selected" : "")
                  + (isCurrent ? " is-current" : "")
                  + (isStranded ? " is-stranded" : "")
                  + (hasDeployedProbe ? " is-probed" : "")
                  + (hasRescueTarget ? " is-rescue-target" : "")
                }
                key={coordinate}
                style={{
                  gridColumn: column + 1,
                  gridRow: row <= 6 ? row : row + 1,
                }}
                data-cost-tier={tier.percentage}
                aria-label={coordinate + (hasDeployedProbe ? ", sonda desplegada" : "") + (hasRescueTarget ? ", señal de rescate" : "") + (isStranded ? ", coordenada de varada" : isCurrent ? ", ubicación actual" : "")}
                aria-pressed={isSelected}
                title={hasRescueTarget ? `Señal de rescate en ${coordinate}` : hasDeployedProbe ? `Sonda desplegada en ${coordinate}` : isStranded ? `Varada en ${coordinate}` : coordinate}
                disabled={disabled}
                onClick={() =>
                  onSelectCell({
                    coordinate,
                    row,
                    column,
                    steps: tier.steps,
                    percentage: tier.percentage,
                  })
                }
              >
                {isCurrent ? (
                  <span className="hangar-zone-cell__current">
                    <Rocket size={10} strokeWidth={1.8} aria-hidden="true" />
                    <span>{coordinate}</span>
                  </span>
                ) : coordinate}
                {hasDeployedProbe ? (
                  <Satellite className="hangar-zone-cell__satellite" size={10} strokeWidth={1.9} aria-label="Sonda desplegada" />
                ) : null}
                {hasRescueTarget ? (
                  <Siren className="hangar-zone-cell__rescue" size={11} strokeWidth={2} aria-label="Señal de rescate" />
                ) : null}
              </button>
            );
          });
        })}
        <div className="hangar-zone-center" style={{ gridColumn: "1 / -1", gridRow: 7 }}>
          <span className="hangar-zone-center__orbit" aria-hidden="true" />
          <span className={"hangar-zone-center__planet" + getPlanetVocationClass(currentPlanetVocation)}><PlanetGlyph size={22} strokeWidth={1.25} /></span>
          <strong title={currentPlanetName}>{currentPlanetName}</strong>
          <span className="hangar-zone-center__orbit" aria-hidden="true" />
        </div>
      </div>
      <ZoneEndpoint {...outerEndpoint} position="outer" />
    </div>
  );
}

function InterplanetaryZonesView({
  ship,
  system,
  deployedProbeCoordinates,
  rescueCoordinates,
  planets,
  travelConfig,
  activeCrewCount,
  interplanetaryTravel,
  now,
  driftStartedAt,
  recoveryWindow,
  driftCoordinate,
  driftReferencePlanetNumber,
  startingInterplanetaryTravel,
  returningInterplanetaryTravel,
  onStartInterplanetaryTravel,
  onReturnInterplanetaryTravel,
}: {
  ship: Ship;
  system: System;
  deployedProbeCoordinates: string[];
  rescueCoordinates: string[];
  planets: Planet[];
  travelConfig: TravelConfig | null;
  activeCrewCount: number | null;
  interplanetaryTravel: InterplanetaryTravel | null;
  now: number;
  driftStartedAt: string | null;
  recoveryWindow: boolean;
  driftCoordinate: string | null;
  driftReferencePlanetNumber: number | null;
  startingInterplanetaryTravel: boolean;
  returningInterplanetaryTravel: boolean;
  onStartInterplanetaryTravel: (coordinate: string) => void;
  onReturnInterplanetaryTravel: () => void;
}) {
  const [selection, setSelection] = useState<ZoneCellSelection | null>(null);
  const activeTrip = interplanetaryTravel?.completed_at === null
      && interplanetaryTravel.status !== "out_of_fuel"
    ? interplanetaryTravel
    : null;
  const hasFuelToNavigate = Number(ship.fuel) > 0;
  const hasNoFuel = !hasFuelToNavigate;
  const isStranded = !activeTrip
    && hasNoFuel
    && Boolean(driftStartedAt)
    && Boolean(driftCoordinate || ship.local_zone_coordinate);
  const showNoFuelNotice = !activeTrip && hasNoFuel && !isStranded;
  const referencePlanetNumber = isStranded
    ? driftReferencePlanetNumber ?? ship.planet_number
    : ship.planet_number;
  const currentPlanet = planets.find((planet) => planet.planet_number === referencePlanetNumber) ?? null;
  const innerNeighbor = planets.find((planet) => planet.planet_number === referencePlanetNumber - 1) ?? null;
  const outerNeighbor = planets.find((planet) => planet.planet_number === referencePlanetNumber + 1) ?? null;
  const currentCoordinate = isStranded
    ? driftCoordinate ?? ship.local_zone_coordinate
    : ship.local_zone_coordinate;
  const currentPoint = parseZoneCoordinate(currentCoordinate);
  const hasLocalZonePosition = Boolean(
    ship.local_zone_coordinate || (isStranded && driftCoordinate),
  );
  const isInLocalZone = Boolean(currentPoint && hasLocalZonePosition);
  useEffect(() => {
    const coordinate = activeTrip?.coordinate ?? (
      isInLocalZone ? currentCoordinate : null
    );
    const point = parseZoneCoordinate(coordinate);

    if (!point) {
      setSelection(null);
      return;
    }

    const tier = getZoneCellTravelTier(point.row, point.column, currentPoint);
    setSelection({
      ...point,
      steps: tier.steps,
      percentage: tier.percentage,
    });
  }, [
    activeTrip?.id,
    activeTrip?.coordinate,
    isInLocalZone,
    currentCoordinate,
    currentPoint?.coordinate,
  ]);

  const orbitalTimeUnit = travelConfig?.orbital_time_unit_seconds ?? null;
  const localTravelSeconds = localTravelSecondsPerDistance(travelConfig);
  const shipSpeed = travelConfig?.ship_speed ?? null;
  const fuelRate = travelConfig?.fuel_per_distance ?? null;
  const elapsedUnits = orbitalTimeUnit && orbitalTimeUnit > 0
    ? elapsedOrbitalUnits(now, system, orbitalTimeUnit)
    : 0;

  const referenceDistanceFor = (side: ZoneSide): number | null => {
    const referencePlanet = side === "inner"
      ? innerNeighbor ?? outerNeighbor
      : outerNeighbor ?? innerNeighbor;

    return currentPlanet && referencePlanet
      ? getOrbitalDistance(currentPlanet, referencePlanet, elapsedUnits)
      : null;
  };

  const selectionIsCurrent = Boolean(
    isInLocalZone
    && selection
    && selection.coordinate === currentPoint?.coordinate,
  );
  const selectedTier = selection
    ? getZoneCellTravelTier(
        selection.row,
        selection.column,
        currentPoint,
      )
    : null;
  const selectedReferenceDistance = selection
    ? referenceDistanceFor(getZoneSide(selection.row))
    : null;
  const previewDistance = selection
    && !selectionIsCurrent
    && selectedTier
    && selectedReferenceDistance !== null
    ? selectedReferenceDistance * selectedTier.fraction
    : null;
  const previewDurationSeconds = previewDistance !== null
    && localTravelSeconds !== null
    && localTravelSeconds > 0
    && shipSpeed !== null
    && shipSpeed > 0
    ? previewDistance / shipSpeed * localTravelSeconds
    : null;
  const previewFuel = previewDistance !== null && fuelRate !== null && fuelRate > 0
    ? previewDistance * fuelRate
    : null;
  const previewFood = previewDurationSeconds !== null && activeCrewCount !== null
    ? estimateFoodConsumption(previewDurationSeconds, activeCrewCount)
    : null;
  const previewWater = previewDurationSeconds !== null && activeCrewCount !== null
    ? estimateWaterConsumption(previewDurationSeconds, activeCrewCount)
    : null;

  const returnTier = currentPoint
    ? getZoneCellTravelTier(currentPoint.row, currentPoint.column)
    : null;
  const returnReferenceDistance = currentPoint
    ? referenceDistanceFor(getZoneSide(currentPoint.row))
    : null;
  const returnDistance = returnTier && returnReferenceDistance !== null
    ? returnReferenceDistance * returnTier.fraction
    : null;
  const returnDurationSeconds = returnDistance !== null
    && localTravelSeconds !== null
    && localTravelSeconds > 0
    && shipSpeed !== null
    && shipSpeed > 0
    ? returnDistance / shipSpeed * localTravelSeconds
    : null;
  const returnFuel = returnDistance !== null && fuelRate !== null && fuelRate > 0
    ? returnDistance * fuelRate
    : null;
  const returnFood = returnDurationSeconds !== null && activeCrewCount !== null
    ? estimateFoodConsumption(returnDurationSeconds, activeCrewCount)
    : null;
  const returnWater = returnDurationSeconds !== null && activeCrewCount !== null
    ? estimateWaterConsumption(returnDurationSeconds, activeCrewCount)
    : null;

  const activeTripRemaining = activeTrip
    ? Math.max(0, (new Date(activeTrip.arrives_at).getTime() - now) / 1000)
    : null;
  const showingReturnEstimate = Boolean(isInLocalZone && selectionIsCurrent && !activeTrip);
  const displayDistance = activeTrip
    ? Number(activeTrip.distance)
    : showingReturnEstimate ? returnDistance : previewDistance;
  const displayDuration = activeTrip
    ? activeTripRemaining
    : showingReturnEstimate ? returnDurationSeconds : previewDurationSeconds;
  const displayFuel = activeTrip
    ? Number(activeTrip.fuel_cost)
    : showingReturnEstimate ? returnFuel : previewFuel;
  const displayFood = showingReturnEstimate ? returnFood : previewFood;
  const displayWater = showingReturnEstimate ? returnWater : previewWater;
  const hasFoodToDepart = ship.food > 0;

  const startDisabled = Boolean(
    activeTrip
    || startingInterplanetaryTravel
    || returningInterplanetaryTravel
    || !selection
    || selectionIsCurrent
    || previewDurationSeconds === null
    || previewFuel === null
    || !hasFuelToNavigate,
  );
  const hasPersistedReturnOrigin = Boolean(
    (ship.local_zone_trip_id || ship.local_zone_planetary_trip_id)
    && ship.local_zone_side
    && currentPoint,
  );
  const returnDisabled = Boolean(
    !isInLocalZone
    || !hasPersistedReturnOrigin
    || activeTrip
    || startingInterplanetaryTravel
    || returningInterplanetaryTravel
    || !hasFuelToNavigate,
  );

  const shouldReturnToPlanet = isInLocalZone && (!selection || selectionIsCurrent);
  const actionLabel = startingInterplanetaryTravel
    ? "Despegando…"
    : returningInterplanetaryTravel
      ? "Regresando…"
      : isInLocalZone
        ? shouldReturnToPlanet ? "Regresar al planeta" : "Desplazarse"
        : "Despegar";
  const actionDisabled = shouldReturnToPlanet ? returnDisabled : startDisabled;
  const routeOriginLabel = activeTrip?.direction === "returning" || showingReturnEstimate
    ? activeTrip?.coordinate ?? currentCoordinate ?? "—"
    : currentPlanet?.name ?? "—";
  const routeDestinationLabel = activeTrip?.direction === "returning" || showingReturnEstimate
    ? currentPlanet?.name ?? "—"
    : activeTrip?.coordinate ?? selection?.coordinate ?? "—";

  return (
    <div className="hangar-view hangar-zones-view">
      <div className="hangar-zone-shell">
        <GlobalZoneGrid
          selection={selection}
          currentCoordinate={currentCoordinate}
          deployedProbeCoordinates={deployedProbeCoordinates}
          rescueCoordinates={rescueCoordinates}
          stranded={isStranded && Boolean(currentCoordinate)}
          currentPoint={currentPoint}
          currentPlanetName={currentPlanet?.name ?? "Planeta"}
          currentPlanetVocation={currentPlanet?.vocation ?? null}
          innerEndpoint={innerNeighbor
            ? { label: innerNeighbor.name, kind: "planet", vocation: innerNeighbor.vocation }
            : { label: "Sol", kind: "sun" }}
          outerEndpoint={outerNeighbor
            ? { label: outerNeighbor.name, kind: "planet", vocation: outerNeighbor.vocation }
            : { label: "Sistema intergaláctico", kind: "galaxy" }}
          disabled={Boolean(activeTrip || startingInterplanetaryTravel || returningInterplanetaryTravel)}
          onSelectCell={setSelection}
        />
      </div>

      <section
        className="hangar-travel-card hangar-travel-footer hangar-zone-travel-footer"
        aria-label={isStranded ? "Estado de deriva interplanetaria" : showNoFuelNotice ? "Sin combustible" : "Desplazamiento interplanetario"}
      >
        {isStranded ? (
          <div className="hangar-travel-footer__body hangar-drift-footer__body">
            <DriftCountdown
              driftStartedAt={driftStartedAt}
              recoveryWindow={recoveryWindow}
              now={now}
              coordinate={currentCoordinate}
              planetName={currentPlanet?.name ?? "Planeta"}
            />
          </div>
        ) : showNoFuelNotice ? (
          <div className="hangar-travel-footer__body hangar-no-fuel-footer__body">
            <NoFuelNotice />
          </div>
        ) : (
          <>
            <div className="port-eyebrow hangar-travel-footer__heading">
              <span className="hangar-travel-route">
                <strong title={routeOriginLabel}>{routeOriginLabel}</strong>
                <span aria-hidden="true">→</span>
                <strong title={routeDestinationLabel}>{routeDestinationLabel}</strong>
              </span>
              {activeTripRemaining !== null ? (
                <span className="hangar-transit-time">
                  <ClockFading size={13} aria-hidden="true" />
                  <strong>{formatDuration(activeTripRemaining)}</strong>
                </span>
              ) : null}
            </div>

            <div className="hangar-travel-footer__body">
              {activeTrip ? (
                <div className="hangar-resource-row" aria-label="Reservas actuales de la nave">
                  <ResourceValue
                    icon={Fuel}
                    label="Combustible a bordo"
                    value={formatFuelQuantity(Number(ship.fuel))}
                  />
                  <ResourceValue
                    icon={Utensils}
                    label="Alimentos a bordo"
                    value={formatResourceAmount(Number(ship.food), "U")}
                  />
                  <ResourceValue
                    icon={Droplets}
                    label="Agua a bordo"
                    value={formatResourceAmount(Number(ship.water), "L")}
                  />
                </div>
              ) : (
                <>
                  <div className="hangar-travel-metrics">
                    <div className="hangar-travel-metric">
                      <RouteArrowRight size={14} strokeWidth={1.8} aria-hidden="true" />
                      <span>{displayDistance !== null && displayDistance !== undefined
                        ? formatOrbitalDistance(Number(displayDistance))
                        : "—"}</span>
                    </div>
                    <div className="hangar-travel-metric hangar-travel-metric--right">
                      <ClockFading size={14} strokeWidth={1.8} aria-hidden="true" />
                      <span>{displayDuration !== null && displayDuration !== undefined
                        ? formatDuration(displayDuration)
                        : "—"}</span>
                    </div>
                  </div>

                  <div className="hangar-resource-row" aria-label="Consumo estimado del desplazamiento">
                    <ResourceValue
                      icon={Fuel}
                      label="Combustible previsto"
                      value={displayFuel !== null && displayFuel !== undefined
                        ? formatFuelQuantity(Number(displayFuel))
                        : "—"}
                    />
                    <ResourceValue
                      icon={Utensils}
                      label="Alimentos previstos"
                      value={displayFood !== null && displayFood !== undefined
                        ? formatResourceAmount(Number(displayFood), "U")
                        : "—"}
                    />
                    <ResourceValue
                      icon={Droplets}
                      label="Agua prevista"
                      value={displayWater !== null && displayWater !== undefined
                        ? formatResourceAmount(Number(displayWater), "L")
                        : "—"}
                    />
                  </div>
                  {showingReturnEstimate && (returnDurationSeconds === null || returnFuel === null) ? (
                    <p className="hangar-travel-estimate-note" role="status">
                      Estimación no disponible. El servidor calculará el regreso al iniciar la maniobra.
                    </p>
                  ) : null}
                </>
              )}

              {!activeTrip && hasFuelToNavigate ? (
                <div className="hangar-zone-actions">
                  <button
                    type="button"
                    className={shouldReturnToPlanet ? "hangar-zone-return-button" : "hangar-confirm-button"}
                    disabled={actionDisabled}
                    onClick={() => {
                      if (shouldReturnToPlanet) {
                        onReturnInterplanetaryTravel();
                      } else if (selection) {
                        onStartInterplanetaryTravel(selection.coordinate);
                      }
                    }}
                  >
                    {actionLabel}
                  </button>
                </div>
              ) : null}
            </div>

            {!activeTrip && !hasFoodToDepart ? (
              <p className="hangar-travel-warning">La reserva de alimentos está agotada. El viaje puede realizarse, pero el salario de la tripulación se duplicará mientras no haya alimentos.</p>
            ) : null}
          </>
        )}
      </section>
    </div>
  );
}

export function HangarPanel(props: HangarPanelProps) {
  const currentPlanetName = getPlanetName(props.planets, props.ship.planet_number);
  const hasFuel = Number(props.ship.fuel) > 0;
  const hasActiveInterplanetaryTravel = props.interplanetaryTravel?.completed_at === null;
  const isInPlanetarySpace = props.ship.space_x !== null && props.ship.space_y !== null;
  const hasLocalZoneState = Boolean(
    props.ship.local_zone_trip_id
    || props.ship.local_zone_side
    || props.ship.local_zone_coordinate,
  );
  const isActuallyDrifting = !hasFuel
    && Boolean(props.driftStartedAt)
    && (isInPlanetarySpace || hasLocalZoneState || Boolean(props.driftCoordinate));
  const isDockedWithNoFuel = !hasFuel
    && !props.activeTravel
    && !hasActiveInterplanetaryTravel
    && !isInPlanetarySpace
    && !hasLocalZoneState
    && !isActuallyDrifting;
  const pausedPlanetaryTravel = props.activeTravel?.status === "out_of_fuel"
    && props.activeTravel.completed_at === null;
  const view = pausedPlanetaryTravel ? "planetary" : props.view;
  const driftStartedAt = isDockedWithNoFuel ? null : props.driftStartedAt;
  const driftCoordinate = isDockedWithNoFuel ? null : props.driftCoordinate;
  const driftReferencePlanetNumber = isDockedWithNoFuel ? null : props.driftReferencePlanetNumber;
  const headerPlanetName = driftReferencePlanetNumber !== null
    ? getPlanetName(props.planets, driftReferencePlanetNumber)
    : currentPlanetName;
  const isInInterplanetaryZone = Boolean(
    props.ship.local_zone_coordinate
    || (!hasFuel && driftCoordinate),
  );
  const content = props.activeTravel && !pausedPlanetaryTravel
    ? <TransitView {...props} />
    : view === "zones"
      ? (
        <InterplanetaryZonesView
          ship={props.ship}
          system={props.system}
          deployedProbeCoordinates={props.deployedProbeCoordinates}
          rescueCoordinates={props.rescueCoordinates}
          planets={props.planets}
          travelConfig={props.travelConfig}
          activeCrewCount={props.activeCrewCount}
          interplanetaryTravel={props.interplanetaryTravel}
          now={props.now}
          driftStartedAt={driftStartedAt}
          recoveryWindow={props.recoveryWindow}
          driftCoordinate={driftCoordinate}
          driftReferencePlanetNumber={driftReferencePlanetNumber}
          startingInterplanetaryTravel={props.startingInterplanetaryTravel}
          returningInterplanetaryTravel={props.returningInterplanetaryTravel}
          onStartInterplanetaryTravel={props.onStartInterplanetaryTravel}
          onReturnInterplanetaryTravel={props.onReturnInterplanetaryTravel}
        />
      )
      : <PlanetaryTravelView
          {...props}
          activeTravel={pausedPlanetaryTravel ? null : props.activeTravel}
          driftStartedAt={driftStartedAt}
          driftCoordinate={driftCoordinate}
          driftReferencePlanetNumber={driftReferencePlanetNumber}
        />;

  return (
    <div className="hangar-panel-shell">
      <HangarHeader
        planetName={headerPlanetName}
        systemCoordinate={props.systemCoordinate}
        view={view}
        disabled={Boolean(
          props.activeTravel
          || props.interplanetaryTravel?.completed_at === null
          || (props.interplanetaryTravel?.direction === "outbound" && props.interplanetaryTravel?.completed_at !== null)
          || props.ship.local_zone_trip_id
          || (!hasFuel && driftCoordinate)
        )}
        onToggleView={props.onToggleView}
      />
      <div className="hangar-panel-content">{content}</div>
    </div>
  );
}
