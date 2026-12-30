import type { Planet, System, Tables } from "../types/database";
import { getOrbitalDistance } from "./orbits.ts";
import { getZoneCellTravelTier, parseZoneCoordinate } from "./interplanetaryZones.ts";

type TravelConfig = Pick<
  Tables<"planetary_travel_config">,
  "orbital_time_unit_seconds" | "ship_speed" | "fuel_per_distance"
>;

type OrbitalPlanet = Pick<Planet, "planet_number" | "orbital_radius" | "initial_phase">;

export type InterplanetaryTravelEstimate = {
  distance: number;
  durationSeconds: number;
  fuel: number;
  food: number;
  water: number;
};

export function estimateInterplanetaryTravel(input: {
  coordinate: string;
  originPlanetNumber: number;
  originCoordinate?: string | null;
  planets: OrbitalPlanet[];
  system: Pick<System, "orbit_epoch">;
  travelConfig: TravelConfig | null;
  activeCrewCount: number | null;
  now: number;
}): InterplanetaryTravelEstimate | null {
  const point = parseZoneCoordinate(input.coordinate);
  const config = input.travelConfig;
  const crewCount = input.activeCrewCount;
  const secondsPerUnit = config?.orbital_time_unit_seconds;
  const shipSpeed = config?.ship_speed;
  const fuelRate = config?.fuel_per_distance;
  if (
    !point
    || !Number.isFinite(input.now)
    || !secondsPerUnit || secondsPerUnit <= 0
    || !shipSpeed || shipSpeed <= 0
    || !fuelRate || fuelRate <= 0
    || crewCount === null || !Number.isFinite(crewCount) || crewCount < 0
  ) return null;

  const currentPlanet = input.planets.find(
    (planet) => planet.planet_number === input.originPlanetNumber,
  );
  const side = point.row <= 6 ? "inner" : "outer";
  const innerNeighbor = input.planets.find(
    (planet) => planet.planet_number === input.originPlanetNumber - 1,
  );
  const outerNeighbor = input.planets.find(
    (planet) => planet.planet_number === input.originPlanetNumber + 1,
  );
  const referencePlanet = side === "inner"
    ? innerNeighbor ?? outerNeighbor
    : outerNeighbor ?? innerNeighbor;
  if (!currentPlanet || !referencePlanet) return null;

  const elapsedUnits = Math.max(
    0,
    (input.now - new Date(input.system.orbit_epoch).getTime()) / 1000 / secondsPerUnit,
  );
  const orbitalDistance = getOrbitalDistance(currentPlanet, referencePlanet, elapsedUnits);
  const originPoint = parseZoneCoordinate(input.originCoordinate ?? null);
  const tier = getZoneCellTravelTier(point.row, point.column, originPoint);
  const distance = orbitalDistance * tier.fraction;
  const durationSeconds = distance / shipSpeed * secondsPerUnit;
  const food = Math.ceil(2 * (durationSeconds / 60) * crewCount + 1);
  const water = 2 * (durationSeconds / 60) * crewCount * 0.75 + 0.75;

  return {
    distance,
    durationSeconds,
    fuel: distance * fuelRate,
    food,
    water,
  };
}

export function formatInterplanetaryTravelDuration(seconds: number): string {
  const total = Math.max(0, Math.ceil(seconds));
  const hours = Math.floor(total / 3600);
  const minutes = Math.floor((total % 3600) / 60);
  const remainingSeconds = total % 60;

  if (hours > 0) return `${hours} h ${minutes} min`;
  if (minutes > 0) return `${minutes} min ${remainingSeconds} s`;
  return `${remainingSeconds} s`;
}
