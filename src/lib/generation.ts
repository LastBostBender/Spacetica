const generationRomanNumerals = ["I", "II", "III", "IV", "V", "VI"];

export function normalizeGeneration(generation: number): number {
  return Number.isFinite(generation) ? Math.max(1, Math.floor(generation)) : 1;
}

export function generationRoman(generation: number): string {
  const normalized = normalizeGeneration(generation);
  return generationRomanNumerals[normalized - 1] ?? String(normalized);
}

export function generationLabel(generation: number): string {
  return "Gen " + generationRoman(generation);
}

export function generationClassName(generation: number): string {
  return "market-good--generation-" + normalizeGeneration(generation);
}
