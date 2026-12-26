const integerNumberFormat = new Intl.NumberFormat("es-ES", { maximumFractionDigits: 0 });
const oneDecimalNumberFormat = new Intl.NumberFormat("es-ES", { maximumFractionDigits: 1 });
const twoDecimalNumberFormat = new Intl.NumberFormat("es-ES", { maximumFractionDigits: 2 });

/**
 * Format gameplay measurements consistently according to their magnitude:
 * under 10 -> at most 2 decimals; 10–99.999... -> at most 1; 100+ -> integer.
 */
export function formatDisplayNumber(value: number): string {
  const magnitude = Math.abs(value);
  const formatter = magnitude >= 100
    ? integerNumberFormat
    : magnitude >= 10
      ? oneDecimalNumberFormat
      : twoDecimalNumberFormat;
  return formatter.format(value);
}


/**
 * Resource percentages must not display 100% until the underlying value is full.
 * This avoids a rounded 99.x% reading being mistaken for a full reservoir.
 */
export function formatDisplayPercentage(value: number): string {
  const percentage = Number.isFinite(value) ? Math.min(100, Math.max(0, value)) : 0;
  return String(percentage >= 100 ? 100 : Math.floor(percentage));
}
