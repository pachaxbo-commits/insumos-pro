import Decimal from "decimal.js";

export type ReceiptCostUnitOption = {
  id: string;
  label: string;
  symbol: string;
  kind: "base" | "weight";
  /** Kilograms per 1 of this unit (for weight units or base units with known kg factor). */
  kilograms: number | null;
  /** Factor to convert a rate in this unit to a rate in the line's base unit (Bs/base = Bs/unit * (baseKg / unitKg) OR using actual weight). */
  conversionFactorToBase: number;
};

export type ReceiptCostUnitLineInput = {
  deliveredBaseQuantity: number;
  baseUnitSymbol: string;
  baseUnitKgFactor?: number | null;
  actualWeightKilograms?: number | null;
  deliveredWeightKilograms?: number | null;
  arrobaFactor?: number | null;
};

export type ReceiptWeightUnit = {
  id: string;
  name: string;
  symbol: string;
  code?: string;
  conversionFactorToBase: number;
};

const WEIGHT_UNIT_ORDER: Record<string, number> = {
  kg: 1,
  libra: 2,
  arroba: 3,
  cuartilla: 4,
  quintal: 5,
  g: 6,
  oz: 7,
};

function normalizeSymbol(value: string | null | undefined) {
  return String(value ?? "").trim().toUpperCase();
}

/**
 * Resolve the canonical KG factor for a line's base unit.
 * Supports canonical weight units and unambiguous legacy_dump weight symbols.
 */
export function resolveWeightFactorFromSymbol(
  symbol: string | null | undefined,
  weightUnits: readonly ReceiptWeightUnit[],
): number | null {
  const token = normalizeSymbol(symbol);
  if (!token) return null;
  const aliases: Record<string, string> = {
    KG: "kg",
    KILO: "kg",
    KILOGRAMO: "kg",
    KILOGRAMOS: "kg",
    LB: "libra",
    LBS: "libra",
    LIBRA: "libra",
    LIBRAS: "libra",
    "@": "arroba",
    ARROBA: "arroba",
    ARROBAS: "arroba",
    CUARTILLA: "cuartilla",
    CUARTILLAS: "cuartilla",
    QQ: "quintal",
    QUINTAL: "quintal",
    QUINTALES: "quintal",
    G: "g",
    GR: "g",
    GRAMO: "g",
    GRAMOS: "g",
    OZ: "oz",
    ONZA: "oz",
    ONZAS: "oz",
  };
  const code = aliases[token];
  if (!code) return null;
  const match = weightUnits.find(
    (unit) =>
      String(unit.code ?? "").toLowerCase() === code
      || normalizeSymbol(unit.symbol) === token,
  );
  if (!match || !Number.isFinite(match.conversionFactorToBase) || match.conversionFactorToBase <= 0) {
    return null;
  }
  return match.conversionFactorToBase;
}

/**
 * Returns valid unit options for displaying/editing the "Tarifa de costo" cell.
 * - Always includes the line's base unit (e.g. Bs/KG, Bs/LIBRA, Bs/UNIDAD).
 * - If the line's base unit has a known KG equivalence OR the delivery recorded
 *   a documented `actualWeightKilograms > 0`, includes compatible weight units
 *   (Bs/KG, Bs/LIBRA, Bs/ARROBA, etc.).
 * - Never invents a weight equivalence for non-weight units without documented weight.
 */
export function getReceiptCostUnitOptions(
  line: ReceiptCostUnitLineInput,
  weightUnits: readonly ReceiptWeightUnit[],
): ReceiptCostUnitOption[] {
  const baseSymbol = normalizeSymbol(line.baseUnitSymbol) || "UD";
  const baseKg =
    line.baseUnitKgFactor != null && Number.isFinite(line.baseUnitKgFactor) && line.baseUnitKgFactor > 0
      ? line.baseUnitKgFactor
      : resolveWeightFactorFromSymbol(line.baseUnitSymbol, weightUnits);

  const documentedKgPerBase =
    baseKg === null
    && line.actualWeightKilograms != null
    && line.actualWeightKilograms > 0
    && line.deliveredBaseQuantity > 0
      ? line.actualWeightKilograms / line.deliveredBaseQuantity
      : null;

  const effectiveKgPerBase = baseKg ?? documentedKgPerBase;

  const options: ReceiptCostUnitOption[] = [
    {
      id: `base:${baseSymbol}`,
      label: `Bs/${baseSymbol}`,
      symbol: baseSymbol,
      kind: "base",
      kilograms: effectiveKgPerBase,
      conversionFactorToBase: 1,
    },
  ];

  if (effectiveKgPerBase === null || effectiveKgPerBase <= 0) {
    return options;
  }

  const sortedWeights = [...weightUnits]
    .filter((unit) => Number.isFinite(unit.conversionFactorToBase) && unit.conversionFactorToBase > 0)
    .sort((left, right) => {
      const leftOrder = WEIGHT_UNIT_ORDER[String(left.code ?? "").toLowerCase()] ?? 99;
      const rightOrder = WEIGHT_UNIT_ORDER[String(right.code ?? "").toLowerCase()] ?? 99;
      return leftOrder - rightOrder || left.symbol.localeCompare(right.symbol, "es");
    });

  const seenSymbols = new Set([baseSymbol]);
  for (const unit of sortedWeights) {
    const symbol = normalizeSymbol(unit.symbol);
    if (!symbol || seenSymbols.has(symbol)) continue;
    // Keep selector compact and useful: prioritize KG, LIBRA, ARROBA, CUARTILLA, QUINTAL
    const code = String(unit.code ?? "").toLowerCase();
    if (["g", "oz"].includes(code)) continue;
    seenSymbols.add(symbol);
    options.push({
      id: unit.id,
      label: `Bs/${symbol}`,
      symbol,
      kind: "weight",
      kilograms: unit.conversionFactorToBase,
      // 1 selected unit = (unitKg / effectiveKgPerBase) base units
      conversionFactorToBase: unit.conversionFactorToBase / effectiveKgPerBase,
    });
  }

  return options;
}

/**
 * Converts a rate expressed in `fromUnit` to the equivalent rate in `toUnit`
 * WITHOUT changing the economic total cost.
 *
 * Example:
 * - 5 Bs/KG -> 56.25 Bs/ARROBA (when 1 ARROBA = 11.25 KG)
 * - 5 Bs/KG -> 2.26796 Bs/LIBRA (when 1 LIBRA = 0.453592 KG)
 * - 0.66666667 Bs/UNIDAD (20 UNIDAD, 3.628736 KG) -> 3.67437345 Bs/KG
 */
export function convertReceiptCostRate(input: {
  rate: Decimal.Value;
  fromUnit: ReceiptCostUnitOption;
  toUnit: ReceiptCostUnitOption;
}): string | null {
  try {
    const rate = new Decimal(input.rate);
    if (!rate.isFinite() || rate.isNegative()) return null;
    if (input.fromUnit.id === input.toUnit.id) return rate.toDecimalPlaces(8).toString();
    const fromFactor = new Decimal(input.fromUnit.conversionFactorToBase);
    const toFactor = new Decimal(input.toUnit.conversionFactorToBase);
    if (!fromFactor.isFinite() || !toFactor.isFinite() || fromFactor.lte(0) || toFactor.lte(0)) {
      return null;
    }
    // ratePerBase = rate / fromFactor; rateInToUnit = ratePerBase * toFactor
    return rate.div(fromFactor).times(toFactor).toDecimalPlaces(8).toString();
  } catch {
    return null;
  }
}

export type EnteredCostConversion = {
  costBaseUnit: string;
  costTotalInput: string;
  costBasis: "commercial_unit" | "actual_weight" | null;
  costRate: string | null;
  costReferenceUnitId: string | null;
  costReferenceUnitSymbol: string | null;
  costReferenceFactorToKg: number | null;
  costQuantity: string | null;
};

/**
 * Converts a user-entered tariff in `selectedUnit` into the line's canonical
 * `costBaseUnit` (Bs per baseUnit) and metadata suitable for persistence.
 */
export function costBaseUnitFromEnteredRate(input: {
  enteredRate: Decimal.Value;
  selectedUnit: ReceiptCostUnitOption;
  line: ReceiptCostUnitLineInput;
}): EnteredCostConversion | null {
  try {
    const rate = new Decimal(input.enteredRate);
    if (!rate.isFinite() || rate.isNegative()) return null;
    const delivered = new Decimal(input.line.deliveredBaseQuantity);
    if (!delivered.isFinite() || delivered.lte(0)) return null;

    if (input.selectedUnit.kind === "base") {
      const costBase = rate.toDecimalPlaces(8);
      const costTotal = delivered.times(costBase).toDecimalPlaces(8);
      return {
        costBaseUnit: costBase.toFixed(8).replace(/\.?0+$/, "") || "0",
        costTotalInput: costTotal.toFixed(8).replace(/\.?0+$/, "") || "0",
        costBasis: null,
        costRate: null,
        costReferenceUnitId: null,
        costReferenceUnitSymbol: null,
        costReferenceFactorToKg: null,
        costQuantity: null,
      };
    }

    const factor = new Decimal(input.selectedUnit.conversionFactorToBase);
    if (!factor.isFinite() || factor.lte(0)) return null;
    const costBase = rate.div(factor).toDecimalPlaces(8);
    const costTotal = delivered.times(costBase).toDecimalPlaces(8);
    const kg = input.selectedUnit.kilograms;

    // If base unit is NOT a weight unit (e.g. UNIDAD) and user entered a weight tariff,
    // record basis = actual_weight against documented kilograms.
    const isActualWeightBasis =
      input.line.baseUnitKgFactor == null
      && input.line.actualWeightKilograms != null
      && input.line.actualWeightKilograms > 0
      && kg != null
      && kg > 0;

    if (isActualWeightBasis) {
      const refQuantity = new Decimal(input.line.actualWeightKilograms!).div(kg).toDecimalPlaces(6);
      const exactTotal = refQuantity.times(rate).toDecimalPlaces(8);
      const exactBase = exactTotal.div(delivered).toDecimalPlaces(8);
      return {
        costBaseUnit: exactBase.toFixed(8).replace(/\.?0+$/, "") || "0",
        costTotalInput: exactTotal.toFixed(8).replace(/\.?0+$/, "") || "0",
        costBasis: "actual_weight",
        costRate: rate.toDecimalPlaces(8).toString(),
        costReferenceUnitId: input.selectedUnit.id,
        costReferenceUnitSymbol: input.selectedUnit.symbol,
        costReferenceFactorToKg: kg,
        costQuantity: refQuantity.toString(),
      };
    }

    return {
      costBaseUnit: costBase.toFixed(8).replace(/\.?0+$/, "") || "0",
      costTotalInput: costTotal.toFixed(8).replace(/\.?0+$/, "") || "0",
      costBasis: "commercial_unit",
      costRate: rate.toDecimalPlaces(8).toString(),
      costReferenceUnitId: null,
      costReferenceUnitSymbol: input.selectedUnit.symbol,
      costReferenceFactorToKg: null,
      costQuantity: delivered.div(factor).toDecimalPlaces(6).toString(),
    };
  } catch {
    return null;
  }
}

/**
 * Formats a numeric rate concisely for display inside the table input or helper text.
 */
export function formatDisplayCostRate(value: string | number | null | undefined): string {
  if (value === null || value === undefined || String(value).trim() === "") return "";
  try {
    const decimal = new Decimal(value);
    if (!decimal.isFinite()) return "";
    return decimal.toDecimalPlaces(6).toString();
  } catch {
    return String(value);
  }
}
