import assert from "node:assert/strict";
import test from "node:test";
import {
  estimateInterplanetaryTravel,
  formatInterplanetaryTravelDuration,
} from "../src/lib/interplanetaryTravelEstimate.ts";

const baseInput = {
  coordinate: "C6",
  originPlanetNumber: 2,
  planets: [
    { planet_number: 1, orbital_radius: 1, initial_phase: 0 },
    { planet_number: 2, orbital_radius: 4, initial_phase: 0.25 },
    { planet_number: 3, orbital_radius: 9, initial_phase: 0.5 },
  ],
  system: { orbit_epoch: "1970-01-01T00:00:00.000Z" },
  travelConfig: {
    orbital_time_unit_seconds: 1,
    ship_speed: 2,
    fuel_per_distance: 3,
  },
  activeCrewCount: 2,
  now: 0,
};

test("rescue route preview uses the same orbital, tier, fuel and consumable model", () => {
  const estimate = estimateInterplanetaryTravel(baseInput);
  assert.ok(estimate);
  const orbitalDistance = Math.sqrt(17);
  const expectedDistance = orbitalDistance * 0.15;
  const expectedDuration = expectedDistance / 2;
  assert.ok(Math.abs(estimate.distance - expectedDistance) < 1e-10);
  assert.ok(Math.abs(estimate.durationSeconds - expectedDuration) < 1e-10);
  assert.equal(estimate.fuel, expectedDistance * 3);
  assert.equal(estimate.food, Math.ceil(2 * (expectedDuration / 60) * 2 + 1));
  assert.ok(Math.abs(estimate.water - (2 * (expectedDuration / 60) * 2 * 0.75 + 0.75)) < 1e-10);
});

test("route preview applies the current local coordinate as the movement origin", () => {
  const estimate = estimateInterplanetaryTravel({
    ...baseInput,
    originCoordinate: "F12",
  });
  assert.ok(estimate);
  assert.ok(Math.abs(estimate.distance - Math.sqrt(17) * 0.75) < 1e-10);
});

test("route preview refuses incomplete travel state or malformed coordinates", () => {
  assert.equal(estimateInterplanetaryTravel({ ...baseInput, coordinate: "G9" }), null);
  assert.equal(estimateInterplanetaryTravel({ ...baseInput, activeCrewCount: null }), null);
  assert.equal(estimateInterplanetaryTravel({ ...baseInput, travelConfig: null }), null);
});

test("duration formatting is consistent with Hangar route cards", () => {
  assert.equal(formatInterplanetaryTravelDuration(61), "1 min 1 s");
  assert.equal(formatInterplanetaryTravelDuration(3661), "1 h 1 min");
});
