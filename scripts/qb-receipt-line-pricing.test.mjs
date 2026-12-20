import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";
import { receiptReferenceAmounts, resolveReceiptHistoricalBaseKilograms, calculateReceiptLine, isCanonicalReceiptArrobaUnit, isUnconfirmedDefaultReceiptCost, resolveReceiptArrobaFactor, resolveReceiptPricingUnit, resolveReceiptSaleReferencePerArroba, sumReceiptAmounts, summarizeReceipts } from
  "../src/lib/qb-receipts/line-pricing.ts";
import { calculateFifoReceiptLineCost, resolveReceiptCostSnapshot } from "../src/lib/qb-receipts/cost-source.ts";

const factors = (distance, exigency, weather, extraordinary) =>
  ({ distance, exigency, weather, extraordinary });

test("un cero predeterminado sin historial no se trata como costo confirmado", () => {
  const initial = { cost: "0", costTouched: false,
    costBaseUnitSnapshot: null, suggestedCostBaseUnit: null };
  assert.equal(isUnconfirmedDefaultReceiptCost(initial), true);
  assert.equal(isUnconfirmedDefaultReceiptCost({ ...initial, costTouched: true }), false);
  assert.equal(isUnconfirmedDefaultReceiptCost({ ...initial, suggestedCostBaseUnit: 0 }), false);
  assert.equal(isUnconfirmedDefaultReceiptCost({ ...initial, costBaseUnitSnapshot: 0 }), false);
});

test("cada producto calcula costo, precio, venta y utilidad independientes", () => {
  const a = calculateReceiptLine({ quantity: 2, costBaseUnit: 100,
    factors: factors(3, 5, 2, 0) });
  const b = calculateReceiptLine({ quantity: 2, costBaseUnit: 100,
    factors: factors(6, 5, 0, 4) });
  assert.equal(a.factorTotalPct, "10");
  assert.equal(a.unitProfit, "10.00000000");
  assert.equal(a.unitSale, "110.00000000");
  assert.equal(a.costTotal, "200.00000000");
  assert.equal(a.saleTotal, "220.00000000");
  assert.equal(a.profitTotal, "20.00000000");
  assert.equal(b.saleTotal, "230.00000000");
  assert.equal(b.profitTotal, "30.00000000");
  const changedA = calculateReceiptLine({ quantity: 2, costBaseUnit: 100,
    factors: factors(3, 15, 2, 0) });
  assert.equal(changedA.saleTotal, "240.00000000");
  assert.equal(b.saleTotal, "230.00000000");
  assert.equal(sumReceiptAmounts([a,b]).saleTotal, "450.00000000");
});

test("decimales, periódicos, cero y valores inválidos", () => {
  const line = calculateReceiptLine({ quantity: "0.5", costBaseUnit: "6.66666667",
    factors: factors("3.25", "5.5", "2.25", 0) });
  assert.equal(line.factorTotalPct, "11");
  assert.equal(line.costTotal, "3.33333334");
  assert.equal(line.saleTotal, "3.70000000");
  const zero = calculateReceiptLine({ quantity: 0, costBaseUnit: 0,
    factors: factors(0,0,0,0) });
  assert.equal(zero.saleTotal, "0.00000000");
  assert.throws(() => calculateReceiptLine({ quantity: -1, costBaseUnit: 1,
    factors: factors(0,0,0,0) }));
  assert.throws(() => calculateReceiptLine({ quantity: 1, costBaseUnit: Infinity,
    factors: factors(0,0,0,0) }));
  assert.throws(() => calculateReceiptLine({ quantity: 1, costBaseUnit: 1,
    factors: factors(NaN,0,0,0) }));
});

test("pedido por Bs conserva la venta fija y calcula utilidad desde costo", () => {
  const line = calculateReceiptLine({ quantity: "2.5", costBaseUnit: "8",
    factors: factors(0,0,0,0), fixedSaleTotal: "30" });
  assert.equal(line.costTotal, "20.00000000");
  assert.equal(line.saleTotal, "30.00000000");
  assert.equal(line.profitTotal, "10.00000000");
});

test("el punto de entrada de costo conserva total efectivo y costo unitario", () => {
  const current = resolveReceiptCostSnapshot({ deliveredQuantity: "3", purchaseCostTotal: "10" });
  assert.equal(current.costTotal, "10.00000000");
  assert.equal(current.costBaseUnit, "3.33333333");
  assert.equal(current.source, "purchase_snapshot");
  const future = resolveReceiptCostSnapshot({ deliveredQuantity: "3", purchaseCostTotal: "10",
    effectiveCostTotal: "12.25" });
  assert.equal(future.costTotal, "12.25000000");
  assert.equal(future.source, "fifo");
  assert.equal(resolveReceiptCostSnapshot({ deliveredQuantity: 1 }), null);
});

test("resumen mensual y general: ratio de sumas, aislamiento de clientes", () => {
  const fixture = [
    { customerId: "P2", date: "2026-07-03", status: "emitido", costTotal: "63.5", saleTotal: "129.5" },
    { customerId: "P2", date: "2026-07-07", status: "emitido", costTotal: "165.2093333333", saleTotal: "197.9093333333" },
    { customerId: "P2", date: "2026-07-10", status: "emitido", costTotal: "167.0053333333", saleTotal: "227.3553333333" },
    { customerId: "P4", date: "2026-07-03", status: "emitido", costTotal: "1855.8449494949", saleTotal: "2127.3249494949" },
    { customerId: "P4", date: "2026-08-01", status: "emitido", costTotal: 1, saleTotal: 2 },
    { customerId: "P4", date: "2026-07-03", status: "anulado", costTotal: 0, saleTotal: 999 },
  ];
  const july = summarizeReceipts(fixture, { year: 2026, month: 7 });
  const p2 = july.customers.find((row) => row.customerId === "P2");
  const p4 = july.customers.find((row) => row.customerId === "P4");
  assert.equal(p2.profitTotal, "159.05000000");
  assert.equal(p2.saleTotal, "554.76466667");
  assert.ok(Math.abs(Number(p2.marginPercent) - 28.669814) < 0.00001);
  assert.equal(p4.profitTotal, "271.48000000");
  assert.ok(Math.abs(Number(p4.marginPercent) - 12.761567) < 0.00001);
  assert.equal(july.selected.length, 4);
  const changed = [...fixture];
  changed[0] = { ...changed[0], saleTotal: "139.5" };
  const after = summarizeReceipts(changed, { year: 2026, month: 7 });
  assert.equal(after.customers.find((row) => row.customerId === "P4").saleTotal, p4.saleTotal);
  assert.equal(after.customers.find((row) => row.customerId === "P2").saleTotal, "564.76466667");
});

test("dos clientes y dos pedidos: cambiar exigencia afecta solo su producto", () => {
  const calculate = (exigency) => calculateReceiptLine({ quantity: 2, costBaseUnit: 100,
    factors: factors(3, exigency, 2, 0) });
  const a1 = calculate(5);
  const a2 = calculateReceiptLine({ quantity: 1.5, costBaseUnit: 20,
    factors: factors(6,5,0,4) });
  const aOtherOrder = calculateReceiptLine({ quantity: 3, costBaseUnit: 10,
    factors: factors(0,0,0,0) });
  const b1 = calculateReceiptLine({ quantity: 2, costBaseUnit: 8,
    factors: factors(2,1,0,0) });
  const b2 = calculateReceiptLine({ quantity: 1, costBaseUnit: 30,
    factors: factors(0,4,0,0) });
  const fixtures = (first) => [
    { customerId: "A", date: "2026-07-02", status: "emitido", ...sumReceiptAmounts([first,a2]) },
    { customerId: "A", date: "2026-07-05", status: "emitido", ...sumReceiptAmounts([aOtherOrder]) },
    { customerId: "B", date: "2026-07-04", status: "emitido", ...sumReceiptAmounts([b1,b2]) },
  ];
  const before = summarizeReceipts(fixtures(a1));
  const after = summarizeReceipts(fixtures(calculate(15)));
  assert.equal(Number(after.total.saleTotal) - Number(before.total.saleTotal), 20);
  assert.equal(after.customers.find((row) => row.customerId === "B").saleTotal,
    before.customers.find((row) => row.customerId === "B").saleTotal);
  assert.equal(fixtures(a1)[1].saleTotal, fixtures(calculate(15))[1].saleTotal);
  assert.equal(a2.saleTotal, "34.50000000");
});

test("migración conserva modo histórico, factores por línea y RPCs con rol", () => {
  const sql = readFileSync("supabase/migrations/20260928010000_qb_receipt_line_pricing.sql", "utf8");
  assert.match(sql, /pricing_mode in \('legacy', 'line_cost_markup'\)/);
  assert.match(sql, /recalculate_qb_receipt_totals_legacy/);
  assert.match(sql, /update_qb_receipt_draft_legacy/);
  assert.match(sql, /QB_LINE_PRICING_USE_LINE_RPC/);
  assert.match(sql, /set_qb_receipt_line_pricing/);
  assert.match(sql, /current_user_role\(\)/);
  assert.match(sql, /line\.distance_factor_percent \+ line\.exigency_factor_percent/);
  assert.match(sql, /cost_base_unit_snapshot is null or cost_total_precise is null/);
  assert.match(sql, /QB_AMOUNT_RECEIPT_FIXED_SALE/);
  assert.match(sql, /sum\(cost_total_precise\), sum\(sale_total_precise\), sum\(profit_total_precise\)/);
  assert.match(sql, /on public\.qb_receipt_lines for select\s+using \(public\.current_user_role\(\) in \('admin','administrador','inventario'\)\)/);
});

test("borradores nuevos aceptan entregas históricas sin depender del editor legacy", () => {
  const sql = readFileSync(
    "supabase/migrations/20260929010000_qb_line_receipts_from_delivered_snapshots.sql",
    "utf8",
  );
  assert.doesNotMatch(sql, /public\.create_qb_receipt_draft\(/);
  assert.match(sql, /pricing_mode\s*\)[\s\S]*'line_cost_markup'/);
  assert.match(sql, /join public\.qb_order_delivery_movements movement/);
  assert.match(sql, /movement\.delivered_base_quantity > 0/);
  assert.match(sql, /coalesce\(product\.is_qb_loss_product, false\) = true/);
  assert.doesNotMatch(sql, /product\.is_active = false/);
  assert.match(sql, /left join public\.qb_product_unit_settings settings/);
  assert.match(sql, /perform public\.recalculate_qb_receipt_totals\(v_receipt_id\)/);
});

test("referencia de venta por arroba usa unidad física o peso medido", () => {
  const base = { isArroba: false, arrobaKilograms: 11.5, unitKilograms: null,
    measuredKilograms: null, deliveredQuantity: 2 };
  assert.equal(resolveReceiptArrobaFactor({ ...base, unitKilograms: 1 }) * 22, 253);
  assert.equal(resolveReceiptArrobaFactor({ ...base, unitKilograms: 0.5 }) * 22, 506);
  assert.equal(resolveReceiptArrobaFactor({ ...base, isArroba: true }) * 22, 22);
  assert.equal(resolveReceiptArrobaFactor(base), null);
  assert.equal(resolveReceiptArrobaFactor({ ...base, measuredKilograms: 4 }) * 22, 126.5);
});

test("referencias por arroba usan 11,25 kg por arroba desde KG físico sin peso adicional", () => {
  const factor = resolveReceiptArrobaFactor({
    isArroba: false,
    arrobaKilograms: 11.25,
    unitKilograms: 1,
    measuredKilograms: null,
    deliveredQuantity: 5,
  });
  assert.equal(factor, 11.25);
  assert.equal(Number((8 * factor).toFixed(2)), 90);
  assert.equal(Number((20 * factor).toFixed(2)), 225);
});

test("tarifa directa por arroba conserva su importe y exige la unidad canónica", () => {
  const directFactor = resolveReceiptArrobaFactor({
    isArroba: true,
    arrobaKilograms: 11.25,
    unitKilograms: 11.25,
    measuredKilograms: null,
    deliveredQuantity: 1,
  });
  assert.equal(directFactor, 1);
  assert.equal(Number((70 * directFactor).toFixed(2)), 70); // costo ref. directo, no costo FIFO ni venta
  assert.equal(Number((95 * directFactor).toFixed(2)), 95); // tarifa de venta directa por arroba
  assert.equal(resolveReceiptArrobaFactor({
    isArroba: true,
    arrobaKilograms: null,
    unitKilograms: null,
    measuredKilograms: null,
    deliveredQuantity: 1,
  }), null);
  assert.equal(isCanonicalReceiptArrobaUnit("arroba-id", "arroba-id"), true);
  assert.equal(isCanonicalReceiptArrobaUnit("legacy-arroba-label", "arroba-id"), false);
  assert.equal(resolveReceiptArrobaFactor({
    isArroba: false,
    arrobaKilograms: 11.25,
    unitKilograms: null,
    measuredKilograms: null,
    deliveredQuantity: 1,
  }), null);
});

test("la unidad de precio guardada prevalece aunque la tarifa sea independiente del catálogo", () => {
  const directArrobaUnit = { id: "arroba-id", code: "arroba" };
  const physicalKgUnit = { id: "kg-id", code: "kg" };
  assert.equal(resolveReceiptPricingUnit(directArrobaUnit, physicalKgUnit), directArrobaUnit);
  assert.equal(resolveReceiptPricingUnit(null, physicalKgUnit), physicalKgUnit);
  assert.equal(resolveReceiptPricingUnit(null, null), null);
});

test("la referencia de venta prioriza la tarifa configurada por arroba sin cambiar el total del recibo", () => {
  const line = calculateReceiptLine({ quantity: 5, costBaseUnit: 12.4,
    factors: factors(0,0,0,0) });
  const directTariffPerArroba = 225;
  const calculatedLineSalePerArroba = 12.4 * resolveReceiptArrobaFactor({
    isArroba: false,
    arrobaKilograms: 11.25,
    unitKilograms: 1,
    measuredKilograms: null,
    deliveredQuantity: 5,
  });
  assert.equal(resolveReceiptSaleReferencePerArroba(directTariffPerArroba, calculatedLineSalePerArroba), 225);
  assert.equal(resolveReceiptSaleReferencePerArroba(null, calculatedLineSalePerArroba), 139.5);
  assert.equal(line.costTotal, "62.00000000");
  assert.equal(line.saleTotal, "62.00000000");
});

test("producto sin stock en bodega inicia pendiente en Bs 0 sin heredar costo", () => {
  const result = calculateFifoReceiptLineCost({
    deliveredQuantity: 4,
    warehouseQuantity: 0,
    unreconciledExternalQuantity: 4,
    consumptions: [],
  });
  assert.deepEqual(result, {
    status: "no_stock",
    source: null,
    costTotal: null,
    costBaseUnit: null,
    knownQuantity: "0.00000000",
    unknownQuantity: "0.00000000",
  });
});

test("costo FIFO de un lote valorizado conserva la tarifa unitaria real", () => {
  const result = calculateFifoReceiptLineCost({
    deliveredQuantity: 3,
    warehouseQuantity: 3,
    consumptions: [{ quantityConsumed: 3, unitCost: 11.5, costStatus: "known" }],
  });
  assert.deepEqual(result, {
    status: "ready",
    source: "fifo",
    costTotal: "34.50000000",
    costBaseUnit: "11.50000000",
    knownQuantity: "3.00000000",
    unknownQuantity: "0.00000000",
  });
});

test("caso obligatorio FIFO de dos lotes: 2 kg a Bs 10 y 3 kg a Bs 14 = Bs 12,40/kg", () => {
  const result = calculateFifoReceiptLineCost({
    deliveredQuantity: 5,
    warehouseQuantity: 5,
    consumptions: [
      { quantityConsumed: 2, unitCost: 10, costStatus: "known" },
      { quantityConsumed: 3, unitCost: 14, costStatus: "known" },
    ],
  });
  assert.deepEqual(result, {
    status: "ready",
    source: "fifo",
    costTotal: "62.00000000",
    costBaseUnit: "12.40000000",
    knownQuantity: "5.00000000",
    unknownQuantity: "0.00000000",
  });
});

test("consumo parcial historico sin costo o entrega mixta externa deja tarifa pendiente sin inventar ceros", () => {
  const historicalUnknown = calculateFifoReceiptLineCost({
    deliveredQuantity: 5,
    warehouseQuantity: 5,
    consumptions: [
      { quantityConsumed: 2, unitCost: 10, costStatus: "known" },
      { quantityConsumed: 3, unitCost: null, costStatus: "historical_unknown" },
    ],
  });
  assert.equal(historicalUnknown.status, "pending_unknown_cost");
  assert.equal(historicalUnknown.costBaseUnit, null);
  assert.equal(historicalUnknown.knownQuantity, "2.00000000");
  assert.equal(historicalUnknown.unknownQuantity, "3.00000000");

  const mixedExternal = calculateFifoReceiptLineCost({
    deliveredQuantity: 5,
    warehouseQuantity: 3,
    unreconciledExternalQuantity: 2,
    consumptions: [{ quantityConsumed: 3, unitCost: 10, costStatus: "known" }],
  });
  assert.equal(mixedExternal.status, "pending_unknown_cost");
  assert.equal(mixedExternal.costBaseUnit, null);
});


test("referencias comerciales usan entregado y snapshots válidos sin un pesaje nuevo",()=>{
 const line={deliveredBaseQuantity:22.5,costArrobaFactor:11.25,arrobaFactor:11.25,costTotalPrecise:"180",saleTotalPrecise:"225",purchaseCostTotal:null,lineTotal:null};
 assert.deepEqual(receiptReferenceAmounts(line),{costPerArroba:90,salePerArroba:112.5});
 assert.deepEqual(receiptReferenceAmounts({...line,commercialArrobaQuantity:2,costArrobaFactor:null,arrobaFactor:null}),{costPerArroba:90,salePerArroba:112.5});
 assert.deepEqual(receiptReferenceAmounts({...line,deliveredBaseQuantity:0,costArrobaFactor:null,arrobaFactor:null}),{costPerArroba:null,salePerArroba:null});
 const proof={product_id:"p",base_unit_id:"legacy",base_unit_symbol:"KG",source_kind:"universal_unit",source_label:"ARROBA",source_quantity:2,base_quantity:22.5,conversion_factor_to_base:11.25,product_presentation_id:null};
 const units={KG:1,ARROBA:11.25};
 assert.equal(resolveReceiptHistoricalBaseKilograms(proof,"p","legacy",units),1);
 assert.equal(resolveReceiptHistoricalBaseKilograms({...proof,base_quantity:2},"p","legacy",units),null);
 assert.equal(resolveReceiptHistoricalBaseKilograms({...proof,source_label:"CAJA"},"p","legacy",units),null);
 assert.equal(resolveReceiptHistoricalBaseKilograms({...proof,source_kind:"product_presentation",source_label:"CAJA",product_presentation_id:"fixed"},"p","legacy",units),1);
 assert.equal(resolveReceiptHistoricalBaseKilograms(proof,"other","legacy",units),null);
});


test("un cero físico explícito conserva costo conocido; un cero heredado queda pendiente",()=>{
 const base={deliveredQuantity:1,warehouseQuantity:1,consumptions:[{quantityConsumed:1,unitCost:0,costStatus:"known"}]};
 assert.equal(calculateFifoReceiptLineCost(base).status,"pending_unknown_cost");
 const physical=calculateFifoReceiptLineCost({...base,consumptions:[{...base.consumptions[0],physicalUnitId:"kg"}]});
 assert.equal(physical.status,"ready");assert.equal(physical.costTotal,"0.00000000");
});
