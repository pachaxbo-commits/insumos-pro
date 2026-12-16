import Decimal from "decimal.js";

export function purchaseTotal(quantity: number, unitPrice: number) {
  if (!Number.isFinite(quantity) || quantity <= 0 || !Number.isFinite(unitPrice) || unitPrice < 0) {
    throw new Error("Cantidad o PU compra inválido.");
  }
  return new Decimal(quantity).mul(unitPrice).toDecimalPlaces(4, Decimal.ROUND_HALF_UP).toNumber();
}

// The receipt snapshot/RPC stores physical conversion factors at 9 decimals.
export function roundPurchaseFactor(value: number) {
  return new Decimal(value).toDecimalPlaces(9, Decimal.ROUND_HALF_UP).toNumber();
}

export type ReferenceUnit = { dimensionId: string; factorToBase: number };

export function hasPurchaseCostPrecision(value: number) {
  return Number.isFinite(value) && new Decimal(value).decimalPlaces() <= 4;
}

export function autoReferencePriceFromPurchaseUnit(
  purchaseUnitPrice: number,
  purchaseUnit: ReferenceUnit & { label: string },
  referenceUnit: ReferenceUnit,
) {
  return referenceCostForUnit(purchaseUnitPrice, purchaseUnit, referenceUnit);
}

export function referenceCostForUnit(
  manualReferencePrice: number,
  referenceUnit: ReferenceUnit,
  receiptBaseUnit: ReferenceUnit,
) {
  if (!Number.isFinite(manualReferencePrice) || manualReferencePrice < 0 ||
    referenceUnit.dimensionId !== receiptBaseUnit.dimensionId ||
    !Number.isFinite(referenceUnit.factorToBase) || referenceUnit.factorToBase <= 0 ||
    !Number.isFinite(receiptBaseUnit.factorToBase) || receiptBaseUnit.factorToBase <= 0) {
    return null;
  }
  return new Decimal(manualReferencePrice).mul(receiptBaseUnit.factorToBase)
    .div(referenceUnit.factorToBase).toDecimalPlaces(8, Decimal.ROUND_HALF_UP).toNumber();
}

// Resolve only a configured physical unit or a product-specific fixed presentation.
// Commercial labels alone never provide a physical equivalence.
export function purchaseReferenceSource(
  productId: string,
  option: { unitId: string | null; presentationId: string | null; isActive?: boolean } | undefined,
  units: Array<ReferenceUnit & { id: string; dimensionCode: string; isActive?: boolean }>,
  presentations: Array<{ id: string; productId: string; baseUnitId: string; conversionFactorToBase: number; isActive?: boolean; allowPurchase?: boolean }>,
): ReferenceUnit | null {
  if (!option || option.isActive === false || Boolean(option.unitId) === Boolean(option.presentationId)) return null;
  const presentation = presentations.find((item) => item.id === option?.presentationId && item.productId === productId);
  if (presentation?.isActive === false || presentation?.allowPurchase === false) return null;
  const unit = units.find((item) => item.id === (option?.unitId ?? presentation?.baseUnitId));
  if (!unit || unit.isActive === false || !unit.dimensionCode || unit.dimensionCode === "legacy_dump") return null;
  const factor = unit.factorToBase * (presentation?.conversionFactorToBase ?? 1);
  return Number.isFinite(factor) && factor > 0 ? { dimensionId: unit.dimensionId, factorToBase: factor } : null;
}

export function calculatedPurchaseReference(price: string, source: ReferenceUnit | null, target: (ReferenceUnit & { isActive?: boolean }) | undefined) {
  return price.trim() && source && target && target.isActive !== false ? referenceCostForUnit(Number(price), source, target) : null;
}

/** Same six decimal physical quantity stored by the purchase RPC. */
export function normalizedPurchasePhysicalQuantity(quantity: string, unit: ReferenceUnit | undefined, inventory: ReferenceUnit | undefined) {
  if (!unit || !inventory || unit.dimensionId !== inventory.dimensionId ||
    !Number.isFinite(Number(quantity)) || Number(quantity) <= 0 ||
    !Number.isFinite(unit.factorToBase) || unit.factorToBase <= 0 ||
    !Number.isFinite(inventory.factorToBase) || inventory.factorToBase <= 0) return null;
  const result = new Decimal(quantity).mul(unit.factorToBase).div(inventory.factorToBase).toDecimalPlaces(6,Decimal.ROUND_HALF_UP).toNumber();
  return result > 0 ? result : null;
}

// A variable commercial package needs a measurement for this purchase, never a
// universal package factor. Match the RPC's total (4 dp) and reference (8 dp).
export function measuredPurchaseReference(price: string, quantity: string, measuredQuantity: string,
  measuredUnit: (ReferenceUnit & { dimensionCode?: string }) | undefined,
  target: (ReferenceUnit & { dimensionCode?: string }) | undefined,
  inventoryUnit?: ReferenceUnit) {
  if (!price.trim() || !Number.isFinite(Number(quantity)) || Number(quantity) <= 0 ||
    !Number.isFinite(Number(price)) || Number(price) < 0 || !measuredUnit || !target ||
    measuredUnit.dimensionCode === "legacy_dump" || target.dimensionCode === "legacy_dump" ||
    !Number.isFinite(Number(measuredQuantity)) || Number(measuredQuantity) <= 0) return null;
  let physicalFactor = new Decimal(measuredQuantity).mul(measuredUnit.factorToBase);
  if (inventoryUnit) {
    const normalized = normalizedPurchasePhysicalQuantity(measuredQuantity,measuredUnit,inventoryUnit);
    if (normalized === null) return null;
    physicalFactor = new Decimal(normalized).mul(inventoryUnit.factorToBase);
  }
  return referenceCostForUnit(purchaseTotal(Number(quantity), Number(price)),
    { dimensionId: measuredUnit.dimensionId, factorToBase: physicalFactor.toNumber() }, target);
}
