import type {
  MatrixLine,
  MatrixOrder,
  OperationalMatrixData,
} from "@/types/operational-matrix";

export type MarketSheetCustomer = {
  key: string;
  name: string;
  location: string | null;
  orderIds: string[];
};

export type MarketSheetLineRef = {
  orderItemId: string;
  orderId: string;
  preparationVersion: number;
  requestedQuantity: number;
  requestedUnitLabel: string;
  requestedNote?: string;
  requestedBaseQuantity: number;
  physicalMeasurementRequired: boolean;
  pendingWeightMeasurement: boolean;
  pendingBaseQuantity: number | null;
  /** Quantity shown in the delivery-selected unit only when its snapshot is verifiable. */
  deliveredQuantity: number;
  deliveredDisplayQuantity: number;
  deliveredUnitLabel: string;
  deliveredDisplayWarning: string | null;
  deliveredBaseQuantity: number;
  deliveredWeightValue: number | null;
  deliveredWeightUnitSymbol: string | null;
  deliveredWeightKg: number | null;
  conversionValid: boolean;
  baseUnitId: string;
  inventoryBaseUnitId: string | null;
  preparationDisplayUnitId: string;
  quantityUnits: MatrixLine["quantityUnits"];
  actualWeightKg: number | null;
  actualWeightValue: number | null;
  actualWeightUnitSymbol: string | null;
  preparedQuantity: number;
  preparationCheck: boolean;
  preparationNote: string;
  originPlanConfirmed: boolean;
  plannedPendingBaseQuantity: number;
  plannedExternalBaseQuantity: number;
  plannedReviewBaseQuantity: number;
  provisionCostUnit: number | null;
};

export type MarketSheetCostUnit = {
  id: string;
  code: string;
  name: string;
  symbol: string;
  kilograms: number;
};

export type MarketSheetRow = {
  key: string;
  productId: string;
  category: string;
  productName: string;
  stockCurrent: number;
  stockAvailable: number | null;
  toProvision: number | null;
  isCoveredByStock: boolean | null;
  unitReviewRequired: boolean;
  productColor: string | null;
  unit: string;
  /** Physical balance symbol, kept separate from the commercial row unit. */
  inventoryUnitSymbol: string;
  /** Requested commercial units across customers in this row. */
  commercialUnits: string[];
  /** Unique commercial unit symbol or "VARIAS" when multiple presentations exist. */
  commercialUnitLabel: string;
  /** True when at least one line in the row uses deferred physical weight. */
  hasDeferredWeightLines: boolean;
  /** True when at least one deferred-weight line still lacks a measured weight. */
  pendingWeightMeasurement: boolean;
  /** Commercial breakdown of lines still waiting for physical weight (e.g. "2 CAJA"). */
  pendingWeightCommercialSummary: string | null;
  /** Operational status of the provision summary row. */
  provisionStatus: "ready" | "pending_weight" | "unit_review";
  /** Original commercial quantities in each customer's original units. */
  quantities: number[];
  /** Commercial quantities per customer, independent of physical conversion. */
  requestedQuantities: Array<number | null>;
  deliveredQuantities: Array<number | null>;
  pendingQuantities: Array<number | null>;
  customerLines: MarketSheetLineRef[][];
  requestedTotal: number | null;
  deliveredTotal: number | null;
  pendingTotal: number | null;
  /** Backwards-compatible name for requestedTotal. */
  total: number | null;
  /** Stock reserved for remaining, undelivered quantities. */
  reserved: number | null;
  controlsActualWeight: boolean;
  actualWeightOrQuantity: number | null;
  baseSalePrice: number | null;
  provisionCostUnit: number | null;
  baseUnitKgFactor: number | null;
  basePriceUnitId: string | null;
  priceUnitSymbol: string | null;
  lines: MarketSheetLineRef[];
};

export type MarketSheetModel = {
  operationalDate: string;
  customers: MarketSheetCustomer[];
  rows: MarketSheetRow[];
  totalLineCount: number;
  customerLineCounts: number[];
  costReferenceUnits: MarketSheetCostUnit[];
};

export function costPerBaseUnitFromReference(
  costPerReferenceUnit: number,
  referenceUnitFactor: number,
  baseUnitFactor: number,
) {
  if (![costPerReferenceUnit, referenceUnitFactor, baseUnitFactor].every(Number.isFinite) ||
    costPerReferenceUnit < 0 || referenceUnitFactor <= 0 || baseUnitFactor <= 0) return null;
  return Number((costPerReferenceUnit * baseUnitFactor / referenceUnitFactor).toFixed(8));
}

export function costPerReferenceUnitFromBase(
  costPerBaseUnit: number,
  referenceUnitFactor: number,
  baseUnitFactor: number,
) {
  if (![costPerBaseUnit, referenceUnitFactor, baseUnitFactor].every(Number.isFinite) ||
    costPerBaseUnit < 0 || referenceUnitFactor <= 0 || baseUnitFactor <= 0) return null;
  return Number((costPerBaseUnit * referenceUnitFactor / baseUnitFactor).toFixed(8));
}

function uniqueText(values: Array<string | null>) {
  return [...new Set(values.map((value) => value?.trim()).filter(Boolean))].join(
    ", ",
  );
}

function buildCustomers(orders: MatrixOrder[]) {
  const grouped = new Map<
    string,
    { orders: MatrixOrder[]; firstPosition: number }
  >();

  for (const order of orders) {
    const current = grouped.get(order.customerKey);
    if (current) {
      current.orders.push(order);
      current.firstPosition = Math.min(current.firstPosition, order.position);
      continue;
    }
    grouped.set(order.customerKey, {
      orders: [order],
      firstPosition: order.position,
    });
  }

  return [...grouped.entries()]
    .sort((left, right) => left[1].firstPosition - right[1].firstPosition)
    .map(([key, group]) => ({
      key,
      name: group.orders[0]?.customerName ?? "Cliente",
      location:
        uniqueText(group.orders.map((order) => order.locationLabel)) || null,
      orderIds: group.orders.map((order) => order.id),
    }));
}

function baseUnitKey(line: MatrixLine) {
  return line.baseUnitId?.trim() || `symbol:${line.baseUnitSymbol.trim().toLocaleLowerCase("es")}`;
}



function roundQuantity(value: number) {
  return Number(value.toFixed(6));
}

export function baseQuantityAsRequestedUnit(
  baseQuantity: number,
  requestedQuantity: number,
  requestedBaseQuantity: number,
) {
  if (
    ![baseQuantity, requestedQuantity, requestedBaseQuantity].every(Number.isFinite) ||
    baseQuantity < 0 || requestedQuantity < 0 || requestedBaseQuantity <= 0
  ) return null;
  return Number((baseQuantity * requestedQuantity / requestedBaseQuantity).toFixed(4));
}

function formatCommercialQuantity(value: number) {
  return new Intl.NumberFormat("es-BO", { maximumFractionDigits: 3 }).format(value);
}

function summarizeCommercialUnits(entries: Array<{ label: string; quantity: number }>) {
  const totals = new Map<string, { label: string; quantity: number }>();
  for (const entry of entries) {
    const cleanLabel = entry.label.trim();
    if (!cleanLabel) continue;
    const key = cleanLabel.toLocaleLowerCase("es");
    const existing = totals.get(key);
    if (existing) {
      existing.quantity += entry.quantity;
    } else {
      totals.set(key, { label: cleanLabel, quantity: entry.quantity });
    }
  }
  return [...totals.values()]
    .map((item) => `${formatCommercialQuantity(roundQuantity(item.quantity))} ${item.label}`)
    .join(" · ");
}

function resolveLineMeasuredBaseQuantity(line: MatrixLine) {
  if (!line.physicalMeasurementRequired) {
    return Math.max(line.requestedBaseQuantity, 0);
  }
  if (line.deliveredBaseQuantity > 0) {
    return line.deliveredBaseQuantity;
  }
  if (line.preparedBaseQuantity > 0) {
    return line.preparedBaseQuantity;
  }
  if (
    line.preparationActualWeightKg !== null &&
    line.preparationActualWeightKg > 0 &&
    line.baseWeightFactorToKg &&
    line.baseWeightFactorToKg > 0
  ) {
    return roundQuantity(line.preparationActualWeightKg / line.baseWeightFactorToKg);
  }
  if (
    line.deliveryActualWeightKg !== null &&
    line.deliveryActualWeightKg > 0 &&
    line.baseWeightFactorToKg &&
    line.baseWeightFactorToKg > 0
  ) {
    return roundQuantity(line.deliveryActualWeightKg / line.baseWeightFactorToKg);
  }
  return null;
}

export function buildMarketSheetModel(
  data: OperationalMatrixData,
): MarketSheetModel {
  const costReferenceUnits = data.weightUnits.filter((unit) => unit.kilograms > 0);
  const customers = buildCustomers(
    data.orders.filter((order) => order.status !== "cancelado"),
  );
  const customerIndexByOrder = new Map<string, number>();
  customers.forEach((customer, customerIndex) => {
    customer.orderIds.forEach((orderId) => {
      customerIndexByOrder.set(orderId, customerIndex);
    });
  });

  const rowGroups = new Map<string, MatrixLine[]>();
  for (const line of data.lines) {
    if (!customerIndexByOrder.has(line.orderId)) continue;
    // A product can have historical requests with different base-unit IDs.
    // Keep those records visible in separate rows; the model below refuses to
    // compare either row against the same stock balance until the unit conflict
    // is resolved instead of adding incompatible quantities or double-using stock.
    const key = `${line.productId}::${baseUnitKey(line)}`;
    rowGroups.set(key, [...(rowGroups.get(key) ?? []), line]);
  }

  const groupsPerProduct = new Map<string, number>();
  for (const lines of rowGroups.values()) {
    const productId = lines[0]?.productId;
    if (productId) groupsPerProduct.set(productId, (groupsPerProduct.get(productId) ?? 0) + 1);
  }

  const physicalRows = [...rowGroups.entries()]
    .map(([key, lines]) => {
      const first = lines[0];
      const quantities = customers.map(() => 0);
      const requestedByCustomer = customers.map(() => 0);
      const deliveredByCustomer = customers.map(() => 0);
      const pendingByCustomer = customers.map(() => 0);
      const conversionKnownByCustomer = customers.map(() => true);
      const weightPendingByCustomer = customers.map(() => false);
      const pendingWeightEntries: Array<{ label: string; quantity: number }> = [];
      const commercialUnits: string[] = [];
      const seenCommercialKeys = new Set<string>();

      for (const line of lines) {
        const cleanCommercial = line.sourceLabel.trim() || first.baseUnitSymbol;
        const commercialKey = cleanCommercial.toLocaleLowerCase("es");
        if (!seenCommercialKeys.has(commercialKey)) {
          seenCommercialKeys.add(commercialKey);
          commercialUnits.push(cleanCommercial);
        }

        const customerIndex = customerIndexByOrder.get(line.orderId);
        if (customerIndex === undefined) continue;
        quantities[customerIndex] += line.requestedQuantity;
        if (line.requestedConversionValid === false) {
          conversionKnownByCustomer[customerIndex] = false;
          continue;
        }
        const delivered = Math.max(line.deliveredBaseQuantity, 0);
        deliveredByCustomer[customerIndex] += delivered;

        if (line.physicalMeasurementRequired) {
          const measuredBase = resolveLineMeasuredBaseQuantity(line);
          if (measuredBase === null || measuredBase <= 0) {
            weightPendingByCustomer[customerIndex] = true;
            pendingWeightEntries.push({
              label: cleanCommercial,
              quantity: line.requestedQuantity,
            });
            continue;
          }
          const effectiveRequested = Math.max(measuredBase, delivered);
          requestedByCustomer[customerIndex] += effectiveRequested;
          pendingByCustomer[customerIndex] += Math.max(effectiveRequested - delivered, 0);
          continue;
        }

        const requested = Math.max(line.requestedBaseQuantity, 0);
        requestedByCustomer[customerIndex] += requested;
        pendingByCustomer[customerIndex] += Math.max(requested - delivered, 0);
      }

      const hasDeferredWeightLines = lines.some((line) => Boolean(line.physicalMeasurementRequired));
      const pendingWeightMeasurement = pendingWeightEntries.length > 0;
      const pendingWeightCommercialSummary = pendingWeightEntries.length
        ? summarizeCommercialUnits(pendingWeightEntries)
        : null;
      const requestedQuantities = requestedByCustomer.map((value, index) =>
        conversionKnownByCustomer[index] && !weightPendingByCustomer[index]
          ? roundQuantity(value)
          : null);
      const deliveredQuantities = deliveredByCustomer.map((value, index) =>
        conversionKnownByCustomer[index] ? roundQuantity(value) : null);
      const pendingQuantities = pendingByCustomer.map((value, index) =>
        conversionKnownByCustomer[index] && !weightPendingByCustomer[index]
          ? roundQuantity(value)
          : null);
      const allConversionsValid = lines.every((line) => line.requestedConversionValid !== false);
      const inventoryUnitMismatch = lines.some((line) =>
        !line.inventoryBaseUnitId || line.inventoryBaseUnitId !== baseUnitKey(line),
      );
      const unitReviewRequired = (groupsPerProduct.get(first.productId) ?? 0) > 1 ||
        !allConversionsValid || inventoryUnitMismatch;
      const provisionStatus: MarketSheetRow["provisionStatus"] = unitReviewRequired
        ? "unit_review"
        : pendingWeightMeasurement
          ? "pending_weight"
          : "ready";

      const requestedTotal = allConversionsValid && !pendingWeightMeasurement
        ? roundQuantity(requestedByCustomer.reduce((sum, value) => sum + value, 0))
        : null;
      const deliveredTotal = allConversionsValid
        ? roundQuantity(deliveredByCustomer.reduce((sum, value) => sum + value, 0))
        : null;
      const pendingTotal = allConversionsValid && !pendingWeightMeasurement
        ? roundQuantity(pendingByCustomer.reduce((sum, value) => sum + value, 0))
        : null;
      const stockCurrent = Number(first.stockCurrent.toFixed(6));
      const stockAvailable = unitReviewRequired ? null : stockCurrent;
      const toProvision = unitReviewRequired || pendingTotal === null
        ? null
        : roundQuantity(Math.max(pendingTotal - stockCurrent, 0));
      const isCoveredByStock = toProvision === null ? null : toProvision === 0;

      // Real weight or quantity entered in preparation
      const controlsActualWeight = Boolean(first.controlsActualWeight);
      let actualWeightOrQuantity: number | null = null;
      if (controlsActualWeight) {
        const hasWeights = lines.some(
          (l) => l.preparationActualWeightKg !== null,
        );
        if (hasWeights) {
          actualWeightOrQuantity = roundQuantity(
            lines
              .reduce(
                (sum, l) => sum + (l.preparationActualWeightKg ?? 0),
                0,
              )
          );
        }
      } else {
        const hasPrepared = lines.some(
          (l) => l.preparationCheck || l.preparedQuantity > 0,
        );
        if (hasPrepared) {
          actualWeightOrQuantity = roundQuantity(lines.reduce(
            (sum, l) => sum + (l.preparedBaseQuantity ?? 0), 0,
          ));
        }
      }

      const lineRefs: MarketSheetLineRef[] = lines.map((l) => {
        const measuredBase = resolveLineMeasuredBaseQuantity(l);
        const linePendingWeight = Boolean(l.physicalMeasurementRequired) && (measuredBase === null || measuredBase <= 0);
        const effectiveRequestedBase = l.physicalMeasurementRequired
          ? (measuredBase ?? 0)
          : l.requestedBaseQuantity;
        return {
          orderItemId: l.orderItemId,
          orderId: l.orderId,
          preparationVersion: l.preparationVersion,
          requestedQuantity: l.requestedQuantity,
          requestedUnitLabel: l.sourceLabel,
          requestedNote: l.requestedNote,
          requestedBaseQuantity: effectiveRequestedBase,
          physicalMeasurementRequired: Boolean(l.physicalMeasurementRequired),
          pendingWeightMeasurement: linePendingWeight,
          pendingBaseQuantity: l.requestedConversionValid !== false && !linePendingWeight
            ? roundQuantity(Math.max(effectiveRequestedBase - l.deliveredBaseQuantity, 0))
            : null,
          deliveredQuantity: l.deliveredQuantity,
          deliveredDisplayQuantity: l.deliveredQuantity,
          deliveredUnitLabel: l.sourceLabel,
          deliveredDisplayWarning: l.requestedConversionValid === false ? "Revisar equivalencia histórica" : null,
          deliveredBaseQuantity: l.deliveredBaseQuantity,
          deliveredWeightValue: l.deliveryActualWeightValue,
          deliveredWeightUnitSymbol: l.deliveryActualWeightUnitSymbol,
          deliveredWeightKg: l.deliveryActualWeightKg,
          conversionValid: l.requestedConversionValid !== false,
          baseUnitId: baseUnitKey(l),
          inventoryBaseUnitId: l.inventoryBaseUnitId ?? null,
          preparationDisplayUnitId: l.preparationDisplayUnitId,
          quantityUnits: l.quantityUnits,
          actualWeightKg: l.preparationActualWeightKg,
          actualWeightValue: l.preparationActualWeightValue,
          actualWeightUnitSymbol: l.preparationActualWeightUnitSymbol,
          preparedQuantity: l.preparedQuantity,
          preparationCheck: l.preparationCheck,
          preparationNote: l.preparationNote,
          originPlanConfirmed: l.originPlanConfirmed,
          plannedPendingBaseQuantity: l.plannedPendingBaseQuantity,
          plannedExternalBaseQuantity: l.plannedExternalBaseQuantity,
          plannedReviewBaseQuantity: l.plannedReviewBaseQuantity,
          provisionCostUnit: l.provisionCostUnit,
        };
      });
      const customerLines = customers.map((customer) => lineRefs.filter((line) =>
        customer.orderIds.includes(line.orderId),
      ));

      const provisionCostUnit =
        lines.find((l) => l.provisionCostUnit !== null)?.provisionCostUnit ?? null;
      const normalizedBaseUnit = first.baseUnitSymbol.trim().toLocaleLowerCase("es");
      const baseUnitKgFactor = costReferenceUnits.find((unit) => unit.id === first.baseUnitId)?.kilograms
        ?? (first.baseUnitId ? null : costReferenceUnits.find((unit) =>
          [unit.code, unit.name, unit.symbol].some((label) => label.trim().toLocaleLowerCase("es") === normalizedBaseUnit),
        )?.kilograms ?? null);

      return {
        key,
        productId: first.productId,
        category: first.categoryName,
        productName: first.productName,
        stockCurrent,
        stockAvailable,
        toProvision,
        isCoveredByStock,
        unitReviewRequired,
        productColor: first.productColor,
        unit: first.baseUnitSymbol,
        inventoryUnitSymbol: first.baseUnitSymbol,
        commercialUnits,
        commercialUnitLabel: commercialUnits.length === 1 ? commercialUnits[0] : "VARIAS",
        hasDeferredWeightLines,
        pendingWeightMeasurement,
        pendingWeightCommercialSummary,
        provisionStatus,
        quantities: quantities.map(roundQuantity),
        requestedQuantities,
        deliveredQuantities,
        pendingQuantities,
        customerLines,
        requestedTotal,
        deliveredTotal,
        pendingTotal,
        total: requestedTotal,
        reserved: pendingTotal,
        controlsActualWeight,
        actualWeightOrQuantity: unitReviewRequired ? null : actualWeightOrQuantity,
        baseSalePrice: first.baseSalePrice,
        provisionCostUnit,
        baseUnitKgFactor,
        basePriceUnitId: first.basePriceUnitId,
        priceUnitSymbol: first.priceUnitSymbol ?? first.baseUnitSymbol,
        lines: lineRefs,
      } satisfies MarketSheetRow;
    })
    .sort(
      (left, right) =>
        left.category.localeCompare(right.category, "es") ||
        left.productName.localeCompare(right.productName, "es") ||
        left.unit.localeCompare(right.unit, "es"),
    );

  const rows = commercialProvisionRows(data, customers, physicalRows);

  const customerLineCounts = customers.map(
    (_, index) => rows.filter((row) => row.quantities[index] > 0).length,
  );

  return {
    operationalDate: data.operationalDate,
    customers,
    rows,
    totalLineCount: customerLineCounts.reduce((sum, count) => sum + count, 0),
    customerLineCounts,
    costReferenceUnits,
  };
}

/** Commercial demand is independent from inventory conversion or weighing.
 * A shared physical balance is allocated once across compatible commercial rows. */
function commercialProvisionRows(data: OperationalMatrixData, customers: MarketSheetCustomer[], physicalRows: MarketSheetRow[]): MarketSheetRow[] {
  const orderCustomer = new Map(customers.flatMap((c,i)=>c.orderIds.map(id=>[id,i] as const)));
  const groups = new Map<string, MatrixLine[]>();
  for (const line of data.lines) {
    if (!orderCustomer.has(line.orderId)) continue;
    const key = JSON.stringify([line.productId, line.sourceUnitId ?? line.sourceLabel.trim().toUpperCase(), line.presentationId ?? null]);
    groups.set(key,[...(groups.get(key) ?? []),line]);
  }
  const entries = [...groups].map(([key, lines])=>{
    const first=lines[0];
    const physical=physicalRows.find(r=>r.productId===first.productId && r.lines.some(l=>l.orderItemId===first.orderItemId))!;
    const ids=new Set(lines.map(l=>l.orderItemId));
    const refs=physicalRows.flatMap(r=>r.lines).filter(l=>ids.has(l.orderItemId));
    const qty=customers.map(()=>0),delivered=customers.map(()=>0);
    for(const line of lines){const i=orderCustomer.get(line.orderId)!;qty[i]+=line.requestedQuantity;delivered[i]+=line.deliveredQuantity;}
    const requested=qty.reduce((a,b)=>a+b,0),done=delivered.reduce((a,b)=>a+b,0);
    const factor=lines.every(l=>l.requestedConversionValid && !l.physicalMeasurementRequired && l.inventoryBaseUnitId===first.baseUnitId && l.baseUnitId===first.baseUnitId && l.basePerSourceQuantity>0 && Math.abs(l.basePerSourceQuantity-first.basePerSourceQuantity)<1e-9) ? first.basePerSourceQuantity : null;
    const row: MarketSheetRow={...physical,key,commercialUnits:[first.sourceLabel],commercialUnitLabel:first.sourceLabel,unit:first.sourceLabel,
      quantities:qty.map(roundQuantity),requestedQuantities:qty.map(roundQuantity),deliveredQuantities:delivered.map(roundQuantity),pendingQuantities:qty.map((v,i)=>roundQuantity(Math.max(v-delivered[i],0))),
      customerLines:customers.map(c=>refs.filter(l=>c.orderIds.includes(l.orderId))),lines:refs,
      requestedTotal:roundQuantity(requested),total:roundQuantity(requested),deliveredTotal:roundQuantity(done),pendingTotal:roundQuantity(qty.reduce((sum,v,i)=>sum+Math.max(v-delivered[i],0),0)),
      stockAvailable:null,toProvision:null,isCoveredByStock:null};
    return {row,factor,baseId:first.baseUnitId};
  }).sort((a,b)=>a.row.category.localeCompare(b.row.category,'es') || a.row.productName.localeCompare(b.row.productName,'es') ||
    Number(a.factor!==1)-Number(b.factor!==1) || a.row.commercialUnitLabel.localeCompare(b.row.commercialUnitLabel,'es'));
  const productGroups=new Map<string,typeof entries>();
  for(const entry of entries)productGroups.set(`${entry.row.productId}:${entry.baseId}`,[...(productGroups.get(`${entry.row.productId}:${entry.baseId}`)??[]),entry]);
  for(const entries of productGroups.values()){
    const compatible=entries.filter(e=>e.factor!==null);
    // A scalar balance never covers two distinct physical bases.
    if(new Set(compatible.map(e=>e.baseId)).size>1)continue;
    let remaining=Math.max(compatible[0]?.row.stockCurrent ?? 0,0);
    for(let i=0;i<compatible.length;i++){
      const {row,factor}=compatible[i];const demand=(row.pendingTotal??0)*factor!;
      const assigned=i===compatible.length-1 ? remaining : Math.min(remaining,demand);
      row.stockAvailable=roundQuantity(assigned/factor!);
      row.toProvision=roundQuantity(Math.max((row.pendingTotal??0)-row.stockAvailable,0));
      row.isCoveredByStock=row.toProvision===0;
      remaining=roundQuantity(Math.max(remaining-Math.min(remaining,assigned),0));
    }
  }
  return entries.map(e=>e.row);
}
