const creditNumberFormat = new Intl.NumberFormat("es-ES", {
  maximumFractionDigits: 2,
});

export function formatCredits(value: number): string {
  const safeValue = Number.isFinite(value) ? value : 0;
  return creditNumberFormat.format(safeValue).replace(/[.\u00A0\u202F]/g, " ");
}
