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
