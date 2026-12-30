export type ZonePoint = {
  coordinate: string;
  row: number;
  column: number;
};

export type ZoneTravelTier = {
  steps: number;
  percentage: number;
  fraction: number;
};

export function parseZoneCoordinate(coordinate: string | null): ZonePoint | null {
  if (!coordinate || !/^[A-F]([1-9]|1[0-2])$/.test(coordinate)) return null;

  return {
    coordinate,
    row: Number(coordinate.slice(1)),
    column: coordinate.charCodeAt(0) - 64,
  };
}

/**
 * Grid columns are canonical 1-based values (A=1 through F=6), matching SQL.
 * The optional origin is used for Manhattan movement between local cells.
 */
export function getZoneCellTravelTier(
  row: number,
  column: number,
  origin: ZonePoint | null = null,
): ZoneTravelTier {
  const steps = origin
    ? Math.abs(row - origin.row) + Math.abs(column - origin.column)
    : 1
      + Math.min(Math.abs(row - 6), Math.abs(row - 7))
      + Math.min(Math.abs(column - 3), Math.abs(column - 4));
  const percentage = steps <= 1 ? 15 : steps === 2 ? 25 : steps === 3 ? 50 : 75;

  return { steps, percentage, fraction: percentage / 100 };
}
