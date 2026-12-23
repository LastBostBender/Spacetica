import { formatDisplayNumber } from "./numberFormat";

export function formatCredits(value: number): string {
  const safeValue = Number.isFinite(value) ? value : 0;
  return formatDisplayNumber(safeValue).replace(/[.\u00A0\u202F]/g, " ");
}
