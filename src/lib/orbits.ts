import type { Planet } from "../types/database";

const FULL_TURN = Math.PI * 2;
const MINIMUM_RADIUS = Number.EPSILON;

export type OrbitalBody = Pick<Planet, "orbital_radius" | "initial_phase">;

export type OrbitalPosition = {
  x: number;
  y: number;
  phase: number;
  radius: number;
};

/**
 * Kepler approximation in normalized time units:
 * a body with radius 1 completes one orbit per time unit.
 */
export function getOrbitalPeriod(radius: number): number {
  if (!Number.isFinite(radius) || radius <= MINIMUM_RADIUS) {
    throw new RangeError("El radio orbital debe ser un número positivo y finito.");
  }

  return radius ** 1.5;
}

/**
 * Returns the normalized orbital phase in [0, 1).
 * elapsedTimeUnits is measured from the system's orbit_epoch.
 */
export function getOrbitalPhase(
  body: OrbitalBody,
  elapsedTimeUnits: number,
): number {
  if (!Number.isFinite(body.initial_phase) || body.initial_phase < 0 || body.initial_phase >= 1) {
    throw new RangeError("La fase inicial debe pertenecer al intervalo [0, 1).");
  }

  if (!Number.isFinite(elapsedTimeUnits)) {
    throw new RangeError("El tiempo transcurrido debe ser finito.");
  }

  const phase = body.initial_phase + elapsedTimeUnits / getOrbitalPeriod(body.orbital_radius);
  return ((phase % 1) + 1) % 1;
}

/**
 * Calculates the planet's position in its coplanar orbital reference frame.
 */
export function getOrbitalPosition(
  body: OrbitalBody,
  elapsedTimeUnits: number,
): OrbitalPosition {
  const phase = getOrbitalPhase(body, elapsedTimeUnits);
  const angle = FULL_TURN * phase;
  const radius = body.orbital_radius;

  return {
    x: radius * Math.cos(angle),
    y: radius * Math.sin(angle),
    phase,
    radius,
  };
}

/**
 * Calculates the instantaneous separation using the law of cosines.
 */
export function getOrbitalDistance(
  first: OrbitalBody,
  second: OrbitalBody,
  elapsedTimeUnits: number,
): number {
  const firstPhase = getOrbitalPhase(first, elapsedTimeUnits);
  const secondPhase = getOrbitalPhase(second, elapsedTimeUnits);
  const angularDifference = FULL_TURN * (firstPhase - secondPhase);
  const firstRadius = first.orbital_radius;
  const secondRadius = second.orbital_radius;

  const squaredDistance =
    firstRadius ** 2 +
    secondRadius ** 2 -
    2 * firstRadius * secondRadius * Math.cos(angularDifference);

  return Math.sqrt(Math.max(0, squaredDistance));
}
