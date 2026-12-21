import Decimal from "decimal.js";

export function isUnconfirmedDefaultReceiptCost(input: {
  cost: string;
  costTouched: boolean;
  costBaseUnitSnapshot: number | string | null;
  suggestedCostBaseUnit: number | string | null | undefined;
}) {
  return input.cost === "0" && !input.costTouched &&
    input.costBaseUnitSnapshot === null && input.suggestedCostBaseUnit === null;
}

export type LineFactors = {
  distance: Decimal.Value;
  exigency: Decimal.Value;
  weather: Decimal.Value;
  extraordinary: Decimal.Value;
};

export type LinePricingInput = {
  quantity: Decimal.Value;
  costBaseUnit: Decimal.Value;
  factors: LineFactors;
  fixedSaleTotal?: Decimal.Value | null;
};

const precision = 8;

function nonnegative(value: Decimal.Value, label: string) {
  const decimal = new Decimal(value);
  if (!decimal.isFinite() || decimal.isNegative()) throw new Error(`${label} inválido`);
  return decimal;
}

export function calculateReceiptLine(input: LinePricingInput) {
  const quantity = nonnegative(input.quantity, "Cantidad");
  const costBaseUnit = nonnegative(input.costBaseUnit, "Costo");
  const factors = Object.values(input.factors).map((value) => nonnegative(value, "Factor"));
  if (factors.some((factor) => factor.greaterThan(1000))) throw new Error("Factor fuera de rango");
  const factorTotalPct = Decimal.sum(...factors);
  const costTotal = quantity.times(costBaseUnit);
  const saleTotal = input.fixedSaleTotal === null || input.fixedSaleTotal === undefined
    ? costTotal.times(new Decimal(1).plus(factorTotalPct.div(100)))
    : nonnegative(input.fixedSaleTotal, "Venta fija");
  const unitProfit = quantity.isZero() ? new Decimal(0)
    : saleTotal.minus(costTotal).div(quantity);
  const unitSale = quantity.isZero() ? new Decimal(0) : saleTotal.div(quantity);
  return {
    factorTotalPct: factorTotalPct.toString(),
    costBaseUnit: costBaseUnit.toFixed(precision),
    unitProfit: unitProfit.toFixed(precision),
    unitSale: unitSale.toFixed(precision),
    costTotal: costTotal.toFixed(precision),
    saleTotal: saleTotal.toFixed(precision),
    profitTotal: saleTotal.minus(costTotal).toFixed(precision),
  };
}

export function resolveReceiptArrobaFactor(input: {
  isArroba: boolean;
  arrobaKilograms: number | null;
  unitKilograms: number | null;
  measuredKilograms: number | null;
  deliveredQuantity: number;
}): number | null {
  if (input.arrobaKilograms === null || input.arrobaKilograms <= 0) return null;
  if (input.isArroba) return 1;
  if (input.unitKilograms !== null && input.unitKilograms > 0) {
    return input.arrobaKilograms / input.unitKilograms;
  }
  if (input.measuredKilograms === null || input.measuredKilograms <= 0 || input.deliveredQuantity <= 0) {
    return null;
  }
  return input.arrobaKilograms * input.deliveredQuantity / input.measuredKilograms;
}

/** The persisted pricing unit is part of the receipt snapshot even when its
 * tariff was edited independently from the current product catalog. */
export function resolveReceiptPricingUnit<T>(
  pricingUnit: T | null | undefined,
  baseUnit: T | null | undefined,
): T | null {
  return pricingUnit ?? baseUnit ?? null;
}

/** Prefer the configured selling tariff converted to @ for reference while
 * keeping the current receipt's calculated sale independent. */
export function resolveReceiptSaleReferencePerArroba(
  configuredPricePerArroba: number | null,
  calculatedPricePerArroba: number | null,
): number | null {
  return configuredPricePerArroba ?? calculatedPricePerArroba;
}

export function isCanonicalReceiptArrobaUnit(
  unitId: string | null | undefined,
  canonicalArrobaUnitId: string | null | undefined,
): boolean {
  return Boolean(unitId && canonicalArrobaUnitId && unitId === canonicalArrobaUnitId);
}

export type ReceiptAmounts = { costTotal: Decimal.Value; saleTotal: Decimal.Value };

export function sumReceiptAmounts(lines: ReceiptAmounts[]) {
  const costTotal = lines.reduce((sum, line) => sum.plus(line.costTotal), new Decimal(0));
  const saleTotal = lines.reduce((sum, line) => sum.plus(line.saleTotal), new Decimal(0));
  const profitTotal = saleTotal.minus(costTotal);
  return {
    costTotal: costTotal.toFixed(precision),
    saleTotal: saleTotal.toFixed(precision),
    profitTotal: profitTotal.toFixed(precision),
    marginPercent: saleTotal.isZero() ? "0" : profitTotal.div(saleTotal).times(100).toString(),
  };
}

export function summarizeReceipts<T extends { customerId: string; date: string; status: string;
  costTotal: Decimal.Value; saleTotal: Decimal.Value }>(
  receipts: T[],
  filter: { customerId?: string; startDate?: string; endDate?: string; year?: number; month?: number } = {},
) {
  const selected = receipts.filter((receipt) => {
    if (receipt.status !== "emitido") return false;
    if (filter.customerId && receipt.customerId !== filter.customerId) return false;
    if (filter.startDate && receipt.date < filter.startDate) return false;
    if (filter.endDate && receipt.date > filter.endDate) return false;
    if (filter.year && Number(receipt.date.slice(0, 4)) !== filter.year) return false;
    if (filter.month && Number(receipt.date.slice(5, 7)) !== filter.month) return false;
    return true;
  });
  const byCustomer = new Map<string, T[]>();
  for (const receipt of selected) byCustomer.set(receipt.customerId,
    [...(byCustomer.get(receipt.customerId) ?? []), receipt]);
  return {
    selected,
    customers: [...byCustomer].map(([customerId, items]) => ({
      customerId, count: items.length, ...sumReceiptAmounts(items),
    })),
    total: sumReceiptAmounts(selected),
  };
}

export type ReceiptTrackingCounts = { sent: number; pendingSend: number; paid: number; pendingPayment: number };

export function summarizeReceiptTracking(
  receipts: readonly { receiptSentAt: string | null; paymentStatus: string }[],
): ReceiptTrackingCounts {
  return receipts.reduce<ReceiptTrackingCounts>((counts, receipt) => {
    if (receipt.receiptSentAt) counts.sent += 1;
    else counts.pendingSend += 1;
    if (receipt.paymentStatus === "pagado" || receipt.paymentStatus === "cobrado") counts.paid += 1;
    else counts.pendingPayment += 1;
    return counts;
  }, { sent: 0, pendingSend: 0, paid: 0, pendingPayment: 0 });
}

export type ReceiptConversionProof = {
  product_id: string; base_unit_id: string; base_unit_symbol: string;
  source_kind: string; source_label: string; source_quantity: number | string;
  base_quantity: number | string; conversion_factor_to_base: number | string;
  product_presentation_id: string | null;
};
/** A referenced historical snapshot is evidence for this receipt only. It does
 * not regularize a legacy unit or create a catalog conversion. */
export function resolveReceiptHistoricalBaseKilograms(proof: ReceiptConversionProof | null | undefined,
  productId: string, baseUnitId: string | null | undefined, canonicalMass: Record<string, number>): number | null {
  if (!proof || proof.product_id !== productId || proof.base_unit_id !== baseUnitId) return null;
  const base = canonicalMass[proof.base_unit_symbol.trim().toUpperCase()];
  const source = canonicalMass[proof.source_label.trim().toUpperCase()];
  const quantity=Number(proof.source_quantity), total=Number(proof.base_quantity), factor=Number(proof.conversion_factor_to_base);
  if (!base || ![quantity,total,factor].every(v=>Number.isFinite(v)&&v>0) || Math.abs(quantity*factor-total)>0.000001) return null;
  if (proof.source_kind === "product_presentation" && proof.product_presentation_id) return base;
  if (proof.source_kind === "universal_unit" && source && Math.abs(factor*base-source)<0.000001) return base;
  return null;
}

export function receiptReferenceAmounts(line: {
  deliveredBaseQuantity: number; costArrobaFactor: number | null; arrobaFactor: number | null;
  costTotalPrecise: string | null; saleTotalPrecise: string | null; purchaseCostTotal: number | null; lineTotal: number | null;
  commercialArrobaQuantity?: number | null;
}, preview?: {costTotal: string; saleTotal: string} | null) {
  const cost=preview?.costTotal ?? line.costTotalPrecise ?? line.purchaseCostTotal;
  const sale=preview?.saleTotal ?? line.saleTotalPrecise ?? line.lineTotal;
  const equivalent=(total: Decimal.Value | null,factor:number|null)=> {
    if(total==null)return null;
    if(line.commercialArrobaQuantity && line.commercialArrobaQuantity>0)return Number(new Decimal(total).div(line.commercialArrobaQuantity).toFixed(8));
    return factor==null || line.deliveredBaseQuantity<=0 ? null : Number(new Decimal(total).div(line.deliveredBaseQuantity).times(factor).toFixed(8));
  };
  return {costPerArroba:equivalent(cost,line.costArrobaFactor),salePerArroba:equivalent(sale,line.arrobaFactor)};
}
