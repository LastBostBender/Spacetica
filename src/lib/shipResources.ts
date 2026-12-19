import { formatDisplayNumber } from "./numberFormat";

export function shipResourcePercentage(current: number, maximum: number): number {
  if (!Number.isFinite(current) || !Number.isFinite(maximum) || maximum <= 0) return 0;
  return Math.min(100, Math.max(0, (current / maximum) * 100));
}

export function formatShipResourcePercentage(current: number, maximum: number): string {
  return formatDisplayNumber(shipResourcePercentage(current, maximum));
}

export function shipResourcePercentageValue(current: number, maximum: number): number {
  return Number(shipResourcePercentage(current, maximum).toFixed(2));
}


export function formatFuelQuantity(litres: number): string {
  const quantity = Number.isFinite(litres) ? Math.max(0, litres) : 0;
  return formatDisplayNumber(quantity) + " L";
}
