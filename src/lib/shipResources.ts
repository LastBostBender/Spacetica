export function shipResourcePercentage(current: number, maximum: number): number {
  if (!Number.isFinite(current) || !Number.isFinite(maximum) || maximum <= 0) return 0;
  return Math.min(100, Math.max(0, (current / maximum) * 100));
}

const shipResourcePercentageFormat = new Intl.NumberFormat("es-ES", {
  minimumFractionDigits: 2,
  maximumFractionDigits: 2,
});

export function formatShipResourcePercentage(current: number, maximum: number): string {
  return shipResourcePercentageFormat.format(shipResourcePercentage(current, maximum));
}

export function shipResourcePercentageValue(current: number, maximum: number): number {
  return Number(shipResourcePercentage(current, maximum).toFixed(2));
}


export function nativeFuelQuantity(energyUnits: number, fuelUnitsPerUnit: number): number {
  const conversion = Number.isFinite(fuelUnitsPerUnit) && fuelUnitsPerUnit > 0
    ? fuelUnitsPerUnit
    : 1;
  return Math.max(0, Number.isFinite(energyUnits) ? energyUnits : 0) / conversion;
}

export function fuelQuantityUnitLabel(unit: string | null | undefined): string {
  if (unit === "kg") return "kg";
  if (unit === "L") return "L";
  if (unit === "package") return "paq.";
  if (unit === "unit") return "U";
  return "UF";
}

const nativeFuelNumberFormat = new Intl.NumberFormat("es-ES", {
  maximumFractionDigits: 1,
});

export function formatFuelQuantity(
  energyUnits: number,
  quantityUnit: string | null | undefined,
  fuelUnitsPerUnit: number | null | undefined,
): string {
  const quantity = nativeFuelQuantity(energyUnits, Number(fuelUnitsPerUnit ?? 1));
  return nativeFuelNumberFormat.format(quantity) + " " + fuelQuantityUnitLabel(quantityUnit);
}
