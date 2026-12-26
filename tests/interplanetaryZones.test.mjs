import assert from "node:assert/strict";
import test from "node:test";
import { getZoneCellTravelTier, parseZoneCoordinate } from "../src/lib/interplanetaryZones.ts";

test("all 72 global coordinates use the same 1-based tier formula as SQL", () => {
  for (let row = 1; row <= 12; row += 1) {
    for (let column = 1; column <= 6; column += 1) {
      const coordinate = String.fromCharCode(64 + column) + row;
      const point = parseZoneCoordinate(coordinate);
      assert.ok(point, coordinate + " must parse");
      assert.equal(point.column, column, coordinate + " column must be 1-based");

      const lateralSteps = Math.min(Math.abs(column - 3), Math.abs(column - 4));
      const radialSteps = Math.min(Math.abs(row - 6), Math.abs(row - 7));
      const sqlSteps = 1 + lateralSteps + radialSteps;
      const expectedPercent = sqlSteps <= 1 ? 15 : sqlSteps === 2 ? 25 : sqlSteps === 3 ? 50 : 75;
      assert.equal(getZoneCellTravelTier(row, column).percentage, expectedPercent, coordinate);
    }
  }
});

test("coordinate parser rejects malformed coordinates", () => {
  assert.equal(parseZoneCoordinate(null), null);
  assert.equal(parseZoneCoordinate("G6"), null);
  assert.equal(parseZoneCoordinate("A0"), null);
  assert.equal(parseZoneCoordinate("A13"), null);
  assert.equal(parseZoneCoordinate("a6"), null);
});

test("A6 and F12 map to canonical one-based columns", () => {
  assert.deepEqual(parseZoneCoordinate("A6"), { coordinate: "A6", row: 6, column: 1 });
  assert.deepEqual(parseZoneCoordinate("F12"), { coordinate: "F12", row: 12, column: 6 });
});
