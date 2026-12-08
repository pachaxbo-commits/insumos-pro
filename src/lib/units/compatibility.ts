export type UnitCompatibilityUnit = {
  id: string;
  dimension_id: string;
  code?: string | null;
  name: string;
  symbol: string;
  conversion_factor_to_base: number;
  is_base?: boolean;
  is_active: boolean;
};

export type UnitCompatibilityPresentation = {
  id: string;
  product_id: string;
  base_unit_id: string;
  name: string;
  symbol: string;
  base_quantity?: number;
  conversion_factor_to_base: number;
  allow_order?: boolean;
  allow_purchase?: boolean;
  is_active: boolean;
};

export type UnitPhysicalClassification =
  | { kind: "currency"; token: string }
  | { kind: "weight"; kgFactor: number; token: string }
  | { kind: "volume"; literFactor: number; token: string }
  | { kind: "discrete"; discreteKey: string; dimensionCode: string | null };

export type OrderUnitCompatibilityMode =
  | "known_conversion"
  | "deferred_weight"
  | "missing_weight_control"
  | "incompatible_dimension"
  | "currency_invalid"
  | "inactive_or_missing";

export type OrderUnitCompatibilityResult = {
  valid: boolean;
  mode: OrderUnitCompatibilityMode;
  physicalMeasurementRequired: boolean;
  conversionFactorToBase: number | null;
  baseWeightFactorToKg: number | null;
  errorCode: string | null;
  message: string | null;
};

export type StoredOrderLineRepairMode = "known_conversion" | "deferred_weight" | null;

export type StoredOrderLineCompatibilityResult = {
  valid: boolean;
  physicalMeasurementRequired: boolean;
  basePerSourceQuantity: number;
  baseWeightFactorToKg: number | null;
  repairMode: StoredOrderLineRepairMode;
  expectedFactor: number | null;
  expectedBaseQuantity: number | null;
  reason: string | null;
  solutionHint: string | null;
};

const CANONICAL_WEIGHT_FALLBACK_KG: Record<string, number> = {
  kg: 1,
  kilogramo: 1,
  kilogramos: 1,
  gr: 0.001,
  gramo: 0.001,
  gramos: 0.001,
  libra: 0.453592,
  libras: 0.453592,
  lb: 0.453592,
  oz: 0.028349523,
  onza: 0.028349523,
  onzas: 0.028349523,
  cuartilla: 2.7,
  cuartillas: 2.7,
  arroba: 11.25,
  arrobas: 11.25,
  quintal: 45,
  quintales: 45,
  qq: 45,
};

const DISCRETE_SYNONYMS: Record<string, string> = {
  unidades: "unidad",
  unid: "unidad",
  und: "unidad",
  u: "unidad",
  cajas: "caja",
  sacos: "saco",
  paquetes: "paquete",
  bolsas: "bolsa",
  bandejas: "bandeja",
  amarros: "amarro",
  cabezas: "cabeza",
  ramos: "ramo",
  latas: "lata",
  docenas: "docena",
  maples: "maple",
  sobres: "sobre",
  botellas: "botella",
  frascos: "frasco",
  jabas: "jaba",
  bidones: "bidon",
  "bidon 5 l": "bidon",
  tiras: "tira",
  barras: "barra",
  cargas: "carga",
  galones: "galon",
};

export function normalizeUnitToken(value: unknown): string {
  return String(value ?? "")
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase()
    .replace(/\./g, "")
    .replace(/[^a-z0-9@]+/g, " ")
    .trim();
}

export function isCurrencyUnitSymbol(symbol: unknown): boolean {
  const token = normalizeUnitToken(symbol);
  return token === "bs" || token === "bob" || token === "boliviano" || token === "bolivianos";
}

function normalizeDiscreteKey(unit: Pick<UnitCompatibilityUnit, "code" | "name" | "symbol">): string {
  const raw = normalizeUnitToken(unit.symbol || unit.name || unit.code);
  return DISCRETE_SYNONYMS[raw] ?? raw;
}

export function resolveWeightFactorToKg(
  unit: UnitCompatibilityUnit | undefined | null,
  allUnits: readonly UnitCompatibilityUnit[],
  dimensionsById: ReadonlyMap<string, string>,
): number | null {
  if (!unit) return null;
  const dimCode = dimensionsById.get(String(unit.dimension_id)) ?? null;
  if (dimCode === "peso") {
    const factor = Number(unit.conversion_factor_to_base);
    return Number.isFinite(factor) && factor > 0 ? factor : null;
  }
  if (dimCode && dimCode !== "legacy_dump") {
    return null;
  }

  const candidateTokens = [unit.code, unit.name, unit.symbol]
    .map(normalizeUnitToken)
    .filter((token) => token.length > 0 && !token.startsWith("legacy "));

  if (!candidateTokens.length) return null;

  const activeWeightUnits = allUnits.filter(
    (candidate) =>
      candidate.is_active &&
      dimensionsById.get(String(candidate.dimension_id)) === "peso" &&
      Number.isFinite(Number(candidate.conversion_factor_to_base)) &&
      Number(candidate.conversion_factor_to_base) > 0,
  );

  for (const token of candidateTokens) {
    const singularToken = token.endsWith("s") && token.length > 3 ? token.slice(0, -1) : token;
    const match = activeWeightUnits.find((candidate) => {
      const weightTokens = [candidate.code, candidate.name, candidate.symbol].map(normalizeUnitToken);
      return weightTokens.includes(token) || weightTokens.includes(singularToken);
    });
    if (match) {
      return Number(match.conversion_factor_to_base);
    }
  }

  if (activeWeightUnits.length === 0) {
    for (const token of candidateTokens) {
      const fallback = CANONICAL_WEIGHT_FALLBACK_KG[token];
      if (fallback) return fallback;
    }
  }

  return null;
}

export function resolveVolumeFactorToLiter(
  unit: UnitCompatibilityUnit | undefined | null,
  allUnits: readonly UnitCompatibilityUnit[],
  dimensionsById: ReadonlyMap<string, string>,
): number | null {
  if (!unit) return null;
  const dimCode = dimensionsById.get(String(unit.dimension_id)) ?? null;
  if (dimCode === "volumen") {
    const factor = Number(unit.conversion_factor_to_base);
    return Number.isFinite(factor) && factor > 0 ? factor : null;
  }
  if (dimCode && dimCode !== "legacy_dump") {
    return null;
  }

  const candidateTokens = [unit.code, unit.name, unit.symbol]
    .map(normalizeUnitToken)
    .filter((token) => token.length > 0 && !token.startsWith("legacy "));

  const activeVolumeUnits = allUnits.filter(
    (candidate) =>
      candidate.is_active &&
      dimensionsById.get(String(candidate.dimension_id)) === "volumen" &&
      Number.isFinite(Number(candidate.conversion_factor_to_base)) &&
      Number(candidate.conversion_factor_to_base) > 0,
  );

  for (const token of candidateTokens) {
    const singularToken = token.endsWith("s") && token.length > 3 ? token.slice(0, -1) : token;
    const match = activeVolumeUnits.find((candidate) => {
      const volumeTokens = [candidate.code, candidate.name, candidate.symbol].map(normalizeUnitToken);
      return volumeTokens.includes(token) || volumeTokens.includes(singularToken);
    });
    if (match) {
      return Number(match.conversion_factor_to_base);
    }
  }

  if (activeVolumeUnits.length === 0) {
    for (const token of candidateTokens) {
      if (token === "litro" || token === "litros" || token === "l" || token === "lt") return 1;
      if (token === "ml" || token === "mililitro" || token === "mililitros") return 0.001;
    }
  }

  return null;
}

export function classifyUnitPhysicalKind(
  unit: UnitCompatibilityUnit,
  allUnits: readonly UnitCompatibilityUnit[],
  dimensionsById: ReadonlyMap<string, string>,
): UnitPhysicalClassification {
  if (isCurrencyUnitSymbol(unit.symbol) || isCurrencyUnitSymbol(unit.name)) {
    return { kind: "currency", token: normalizeUnitToken(unit.symbol || unit.name) };
  }
  const kgFactor = resolveWeightFactorToKg(unit, allUnits, dimensionsById);
  if (kgFactor !== null && kgFactor > 0) {
    return { kind: "weight", kgFactor, token: normalizeUnitToken(unit.symbol || unit.name) };
  }
  const literFactor = resolveVolumeFactorToLiter(unit, allUnits, dimensionsById);
  if (literFactor !== null && literFactor > 0) {
    return { kind: "volume", literFactor, token: normalizeUnitToken(unit.symbol || unit.name) };
  }
  return {
    kind: "discrete",
    discreteKey: normalizeDiscreteKey(unit),
    dimensionCode: dimensionsById.get(String(unit.dimension_id)) ?? null,
  };
}

export function evaluateOrderUnitCompatibility({
  baseUnit,
  controlsActualWeight,
  sourceUnit,
  presentation,
  allUnits,
  dimensionsById,
}: {
  baseUnit: UnitCompatibilityUnit | undefined | null;
  controlsActualWeight: boolean;
  sourceUnit?: UnitCompatibilityUnit | undefined | null;
  presentation?: UnitCompatibilityPresentation | undefined | null;
  allUnits: readonly UnitCompatibilityUnit[];
  dimensionsById: ReadonlyMap<string, string>;
}): OrderUnitCompatibilityResult {
  if (!baseUnit || !baseUnit.is_active) {
    return {
      valid: false,
      mode: "inactive_or_missing",
      physicalMeasurementRequired: false,
      conversionFactorToBase: null,
      baseWeightFactorToKg: null,
      errorCode: "QB_BASE_UNIT_INVALID",
      message: "La unidad física de inventario del producto no existe o está inactiva.",
    };
  }

  const baseClass = classifyUnitPhysicalKind(baseUnit, allUnits, dimensionsById);
  const baseWeightFactorToKg = baseClass.kind === "weight" ? baseClass.kgFactor : null;
  const baseLabel = baseUnit.symbol || baseUnit.name;

  if (baseClass.kind === "currency") {
    return {
      valid: false,
      mode: "currency_invalid",
      physicalMeasurementRequired: false,
      conversionFactorToBase: null,
      baseWeightFactorToKg: null,
      errorCode: "QB_CURRENCY_BASE_UNIT",
      message: `La unidad base actual (${baseLabel}) es monetaria y no representa inventario físico. Corrígela a KG, UNIDAD o LITRO antes de operar.`,
    };
  }

  if (presentation) {
    if (!presentation.is_active || presentation.allow_order === false) {
      return {
        valid: false,
        mode: "inactive_or_missing",
        physicalMeasurementRequired: false,
        conversionFactorToBase: null,
        baseWeightFactorToKg,
        errorCode: "QB_PRESENTATION_INACTIVE",
        message: `La presentación ${presentation.symbol || presentation.name} no está activa para pedidos.`,
      };
    }
    const factor = Number(presentation.conversion_factor_to_base);
    if (!Number.isFinite(factor) || factor <= 0) {
      return {
        valid: false,
        mode: "inactive_or_missing",
        physicalMeasurementRequired: false,
        conversionFactorToBase: null,
        baseWeightFactorToKg,
        errorCode: "QB_PRESENTATION_FACTOR_INVALID",
        message: `La presentación ${presentation.symbol || presentation.name} tiene un factor de conversión inválido.`,
      };
    }
    if (presentation.base_unit_id !== baseUnit.id) {
      return {
        valid: false,
        mode: "incompatible_dimension",
        physicalMeasurementRequired: false,
        conversionFactorToBase: null,
        baseWeightFactorToKg,
        errorCode: "QB_PRESENTATION_BASE_MISMATCH",
        message: `La presentación ${presentation.symbol || presentation.name} no apunta a la unidad física de inventario (${baseLabel}) del producto.`,
      };
    }
    return {
      valid: true,
      mode: "known_conversion",
      physicalMeasurementRequired: false,
      conversionFactorToBase: Number(factor.toFixed(9)),
      baseWeightFactorToKg,
      errorCode: null,
      message: null,
    };
  }

  if (!sourceUnit || !sourceUnit.is_active) {
    return {
      valid: false,
      mode: "inactive_or_missing",
      physicalMeasurementRequired: false,
      conversionFactorToBase: null,
      baseWeightFactorToKg,
      errorCode: "QB_SOURCE_UNIT_INVALID",
      message: "La unidad comercial seleccionada no existe o está inactiva.",
    };
  }

  const sourceClass = classifyUnitPhysicalKind(sourceUnit, allUnits, dimensionsById);
  const sourceLabel = sourceUnit.symbol || sourceUnit.name;

  if (sourceClass.kind === "currency") {
    return {
      valid: false,
      mode: "currency_invalid",
      physicalMeasurementRequired: false,
      conversionFactorToBase: null,
      baseWeightFactorToKg,
      errorCode: "QB_CURRENCY_SOURCE_UNIT",
      message: `${sourceLabel} es una unidad monetaria, no una unidad comercial física.`,
    };
  }

  if (sourceUnit.id === baseUnit.id) {
    return {
      valid: true,
      mode: "known_conversion",
      physicalMeasurementRequired: false,
      conversionFactorToBase: 1,
      baseWeightFactorToKg,
      errorCode: null,
      message: null,
    };
  }

  if (baseClass.kind === "weight" && sourceClass.kind === "weight") {
    const factor = Number((sourceClass.kgFactor / baseClass.kgFactor).toFixed(9));
    return {
      valid: true,
      mode: "known_conversion",
      physicalMeasurementRequired: false,
      conversionFactorToBase: factor,
      baseWeightFactorToKg,
      errorCode: null,
      message: null,
    };
  }

  if (baseClass.kind === "volume" && sourceClass.kind === "volume") {
    const factor = Number((sourceClass.literFactor / baseClass.literFactor).toFixed(9));
    return {
      valid: true,
      mode: "known_conversion",
      physicalMeasurementRequired: false,
      conversionFactorToBase: factor,
      baseWeightFactorToKg,
      errorCode: null,
      message: null,
    };
  }

  if (baseClass.kind === "discrete" && sourceClass.kind === "discrete") {
    if (sourceClass.discreteKey && sourceClass.discreteKey === baseClass.discreteKey) {
      return {
        valid: true,
        mode: "known_conversion",
        physicalMeasurementRequired: false,
        conversionFactorToBase: 1,
        baseWeightFactorToKg,
        errorCode: null,
        message: null,
      };
    }

    const baseFactor = Number(baseUnit.conversion_factor_to_base);
    const sourceFactor = Number(sourceUnit.conversion_factor_to_base);
    const isCanonicalMultiple =
      baseClass.dimensionCode !== null &&
      baseClass.dimensionCode !== "legacy_dump" &&
      sourceUnit.dimension_id === baseUnit.dimension_id &&
      Number.isFinite(baseFactor) &&
      baseFactor > 0 &&
      Number.isFinite(sourceFactor) &&
      sourceFactor > 0 &&
      (sourceFactor !== 1 || baseFactor !== 1);

    if (isCanonicalMultiple) {
      return {
        valid: true,
        mode: "known_conversion",
        physicalMeasurementRequired: false,
        conversionFactorToBase: Number((sourceFactor / baseFactor).toFixed(9)),
        baseWeightFactorToKg,
        errorCode: null,
        message: null,
      };
    }

    return {
      valid: false,
      mode: "incompatible_dimension",
      physicalMeasurementRequired: false,
      conversionFactorToBase: null,
      baseWeightFactorToKg,
      errorCode: "QB_CONTAINER_REQUIRES_PRESENTATION",
      message: `No existe equivalencia fija entre ${sourceLabel} y el inventario en ${baseLabel}. Configura una presentación del producto con cuántas ${baseLabel} contiene 1 ${sourceLabel}.`,
    };
  }

  if (baseClass.kind === "weight" && sourceClass.kind === "discrete") {
    if (controlsActualWeight) {
      return {
        valid: true,
        mode: "deferred_weight",
        physicalMeasurementRequired: true,
        conversionFactorToBase: null,
        baseWeightFactorToKg,
        errorCode: null,
        message: null,
      };
    }
    return {
      valid: false,
      mode: "missing_weight_control",
      physicalMeasurementRequired: false,
      conversionFactorToBase: null,
      baseWeightFactorToKg,
      errorCode: "QB_DEFERRED_WEIGHT_REQUIRES_CONTROL",
      message: `La presentación comercial ${sourceLabel} no tiene peso fijo hacia ${baseLabel}. Activa "Controla peso real" en el producto para registrar el peso físico en Preparación/Entrega o crea una presentación con equivalencia fija.`,
    };
  }

  if (baseClass.kind === "discrete" && sourceClass.kind === "weight") {
    return {
      valid: false,
      mode: "incompatible_dimension",
      physicalMeasurementRequired: false,
      conversionFactorToBase: null,
      baseWeightFactorToKg,
      errorCode: "QB_WEIGHT_ON_DISCRETE_INVENTORY",
      message: `El inventario de este producto se controla en ${baseLabel} (unidades discretas) y no convierte peso (${sourceLabel}) en unidades automáticamente. Solicítalo en ${baseLabel} o cambia la unidad física de inventario si corresponde.`,
    };
  }

  return {
    valid: false,
    mode: "incompatible_dimension",
    physicalMeasurementRequired: false,
    conversionFactorToBase: null,
    baseWeightFactorToKg,
    errorCode: "QB_INCOMPATIBLE_UNIT_DIMENSION",
    message: `La unidad comercial ${sourceLabel} no tiene equivalencia válida hacia el inventario en ${baseLabel}. Configura una presentación con equivalencia explícita.`,
  };
}

export function evaluateStoredOrderLineCompatibility({
  requestedQuantity,
  requestedBaseQuantity,
  storedFactor,
  storedPhysicalMeasurementRequired,
  sourceLabel,
  baseUnitSymbol,
  baseUnit,
  sourceUnit,
  presentationId,
  presentation,
  controlsActualWeight,
  allUnits,
  dimensionsById,
}: {
  requestedQuantity: number;
  requestedBaseQuantity: number | null;
  storedFactor: number | null;
  storedPhysicalMeasurementRequired: boolean;
  sourceLabel: string;
  baseUnitSymbol: string;
  baseUnit: UnitCompatibilityUnit | undefined | null;
  sourceUnit: UnitCompatibilityUnit | undefined | null;
  presentationId: string | null;
  presentation?: UnitCompatibilityPresentation | undefined | null;
  controlsActualWeight: boolean;
  allUnits: readonly UnitCompatibilityUnit[];
  dimensionsById: ReadonlyMap<string, string>;
}): StoredOrderLineCompatibilityResult {
  const baseClass = baseUnit
    ? classifyUnitPhysicalKind(baseUnit, allUnits, dimensionsById)
    : null;
  const baseWeightFactorToKg =
    baseClass?.kind === "weight" ? baseClass.kgFactor : null;

  if (!baseUnit || baseClass?.kind === "currency") {
    return {
      valid: false,
      physicalMeasurementRequired: false,
      basePerSourceQuantity: 0,
      baseWeightFactorToKg: null,
      repairMode: null,
      expectedFactor: null,
      expectedBaseQuantity: null,
      reason: `La unidad física del pedido (${baseUnitSymbol || "sin unidad"}) no es una unidad de inventario válida.`,
      solutionHint: "Regulariza la unidad física del producto desde Productos antes de operar esta línea.",
    };
  }

  if (storedPhysicalMeasurementRequired) {
    const sourceClass = sourceUnit
      ? classifyUnitPhysicalKind(sourceUnit, allUnits, dimensionsById)
      : null;
    if (baseClass?.kind === "weight" && sourceClass?.kind === "discrete" && controlsActualWeight) {
      return {
        valid: true,
        physicalMeasurementRequired: true,
        basePerSourceQuantity: 0,
        baseWeightFactorToKg,
        repairMode: null,
        expectedFactor: null,
        expectedBaseQuantity: null,
        reason: null,
        solutionHint: null,
      };
    }
    return {
      valid: false,
      physicalMeasurementRequired: false,
      basePerSourceQuantity: 0,
      baseWeightFactorToKg,
      repairMode: null,
      expectedFactor: null,
      expectedBaseQuantity: null,
      reason: !controlsActualWeight
        ? `Esta línea de ${sourceLabel} requiere medición de peso real, pero el producto tiene "Controla peso real" desactivado.`
        : `Esta línea fue marcada con medición física diferida, pero ${sourceLabel} → ${baseUnitSymbol} no admite medición de peso.`,
      solutionHint: !controlsActualWeight
        ? 'Activa "Controla peso real" en la configuración del producto para habilitar la línea.'
        : "Revisa la unidad solicitada del pedido.",
    };
  }

  // Product presentations capture an immutable conversion snapshot at order creation time.
  if (presentationId) {
    const qty = Number(requestedQuantity);
    const baseQty = Number(requestedBaseQuantity ?? 0);
    const factor = Number(storedFactor ?? 0);
    if (
      qty > 0 &&
      baseQty > 0 &&
      factor > 0 &&
      Number.isFinite(qty) &&
      Number.isFinite(baseQty) &&
      Number.isFinite(factor)
    ) {
      const ratio = baseQty / qty;
      const tolerance = Math.max(0.00001, Math.abs(factor) * 0.00001);
      if (Math.abs(ratio - factor) <= tolerance) {
        return {
          valid: true,
          physicalMeasurementRequired: false,
          basePerSourceQuantity: ratio,
          baseWeightFactorToKg,
          repairMode: null,
          expectedFactor: factor,
          expectedBaseQuantity: baseQty,
          reason: null,
          solutionHint: null,
        };
      }
    }
  }

  const expected = evaluateOrderUnitCompatibility({
    baseUnit,
    controlsActualWeight,
    sourceUnit,
    presentation: presentationId ? presentation : null,
    allUnits,
    dimensionsById,
  });

  if (expected.valid && expected.mode === "known_conversion" && expected.conversionFactorToBase !== null) {
    const qty = Number(requestedQuantity);
    const baseQty = Number(requestedBaseQuantity ?? 0);
    const factor = Number(storedFactor ?? 0);
    const expectedFactor = expected.conversionFactorToBase;
    const expectedBase = Number((qty * expectedFactor).toFixed(6));

    const factorTolerance = Math.max(0.00001, Math.abs(expectedFactor) * 0.00001);
    const baseTolerance = Math.max(0.0001, Math.abs(expectedBase) * 0.00001);

    const snapshotMatches =
      qty > 0 &&
      baseQty > 0 &&
      factor > 0 &&
      Math.abs(factor - expectedFactor) <= factorTolerance &&
      Math.abs(baseQty - expectedBase) <= baseTolerance;

    if (snapshotMatches) {
      return {
        valid: true,
        physicalMeasurementRequired: false,
        basePerSourceQuantity: baseQty / qty,
        baseWeightFactorToKg,
        repairMode: null,
        expectedFactor,
        expectedBaseQuantity: expectedBase,
        reason: null,
        solutionHint: null,
      };
    }

    return {
      valid: false,
      physicalMeasurementRequired: false,
      basePerSourceQuantity: 0,
      baseWeightFactorToKg,
      repairMode: "known_conversion",
      expectedFactor,
      expectedBaseQuantity: expectedBase,
      reason: `Pedido histórico con equivalencia inválida: registró ${qty} ${sourceLabel} como ${baseQty} ${baseUnitSymbol} (factor ${factor || 0}) en lugar de ${expectedBase} ${baseUnitSymbol} (1 ${sourceLabel} = ${expectedFactor} ${baseUnitSymbol}).`,
      solutionHint: `Un administrador puede aplicar la equivalencia canónica (${expectedBase} ${baseUnitSymbol}) con auditoría sin recrear el pedido.`,
    };
  }

  if (expected.valid && expected.mode === "deferred_weight") {
    const qty = Number(requestedQuantity);
    const baseQty = Number(requestedBaseQuantity ?? 0);
    return {
      valid: false,
      physicalMeasurementRequired: false,
      basePerSourceQuantity: 0,
      baseWeightFactorToKg,
      repairMode: "deferred_weight",
      expectedFactor: null,
      expectedBaseQuantity: null,
      reason: `Pedido histórico con equivalencia falsa: registró ${qty} ${sourceLabel} como ${baseQty} ${baseUnitSymbol} fijos (factor ${storedFactor ?? 0}), pero ${sourceLabel} no tiene peso fijo.`,
      solutionHint: "Un administrador puede habilitar medición de peso físico diferido en esta línea para preparar y registrar el peso real sin inventar equivalencias.",
    };
  }

  return {
    valid: false,
    physicalMeasurementRequired: false,
    basePerSourceQuantity: 0,
    baseWeightFactorToKg,
    repairMode: null,
    expectedFactor: null,
    expectedBaseQuantity: null,
    reason: expected.message ?? `La conversión ${sourceLabel} → ${baseUnitSymbol} no es válida.`,
    solutionHint:
      expected.mode === "missing_weight_control"
        ? 'Activa "Controla peso real" en el producto y luego habilita medición diferida en el pedido.'
        : "Corrige la unidad solicitada del pedido o configura una presentación válida para este producto.",
  };
}
