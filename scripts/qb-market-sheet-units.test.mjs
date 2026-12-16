import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import ExcelJS from "exceljs";

import { buildMarketSheetModel } from "../src/lib/market-sheet/model.ts";
import { buildMarketWorkbook } from "../src/lib/market-sheet/workbook.ts";

function makeOrder(id, customerKey, customerName, position) {
  return {
    id,
    customerKey,
    reference: id.toUpperCase(),
    customerName,
    locationLabel: null,
    customerNotes: "",
    status: "en_preparacion",
    updatedAt: "2026-12-07T12:00:00.000Z",
    position,
    positionVersion: 1,
    preparationStatus: "en_preparacion",
    deliveryStatus: null,
  };
}

function makeLine(overrides) {
  return {
    orderItemId: "item-1",
    orderId: "ord-1",
    productId: "prod-1",
    productName: "Producto",
    stockCurrent: 90,
    productColor: "#FFFFFF",
    controlsActualWeight: true,
    categoryName: "Verduras",
    sourceLabel: "KG",
    quantityUnits: [{ id: "original", label: "KG", sourceQuantity: 1 }],
    baseUnitId: "unit-kg",
    inventoryBaseUnitId: "unit-kg",
    baseUnitSymbol: "KG",
    physicalMeasurementRequired: false,
    baseWeightFactorToKg: 1,
    priceUnitSymbol: "KG",
    baseSalePrice: null,
    basePriceUnitId: null,
    hasWeightBasedPrice: false,
    provisionCostUnit: null,
    requestedQuantity: 1,
    requestedBaseQuantity: 1,
    basePerSourceQuantity: 1,
    requestedConversionValid: true,
    requestedNote: "",
    requestedVersion: 1,
    preparedQuantity: 0,
    preparedBaseQuantity: 0,
    preparationDisplayUnitId: "original",
    preparationCheck: false,
    preparationAutoFillPreviousQuantity: null,
    preparationAutoFillRequested: false,
    preparationAutoFillResetRequested: false,
    preparationActualWeightKg: null,
    preparationActualWeightValue: null,
    preparationActualWeightUnitId: null,
    preparationActualWeightUnitSymbol: null,
    preparationActualWeightFactorToKg: null,
    preparationNote: "",
    originPlanConfirmed: false,
    plannedPendingBaseQuantity: 0,
    plannedExternalBaseQuantity: 0,
    plannedReviewBaseQuantity: 0,
    preparationVersion: 1,
    preparedBy: null,
    preparedAt: null,
    externalQuantity: 0,
    externalBaseQuantity: 0,
    deliveredQuantity: 0,
    deliveredBaseQuantity: 0,
    deliveryDisplayUnitId: "original",
    deliveryCheck: false,
    deliveryActualWeightKg: null,
    deliveryActualWeightValue: null,
    deliveryActualWeightUnitId: null,
    deliveryActualWeightUnitSymbol: null,
    deliveryActualWeightFactorToKg: null,
    deliveryNote: "",
    deliveryWarehouseBaseQuantity: 0,
    deliveryPendingBaseQuantity: 0,
    deliveryExternalBaseQuantity: 0,
    deliveryReviewBaseQuantity: 0,
    deliverySourceConfirmed: false,
    deliveryVersion: 0,
    deliveredBy: null,
    deliveredAt: null,
    deliveryMovementId: null,
    reconciliation: null,
    ...overrides,
  };
}

test("Hoja de Provisión distingue unidad comercial e inventario y marca peso pendiente sin bloquear stock", async () => {
  const data = {
    operationalDate: "2026-12-07",
    role: "administrador",
    weightUnits: [{ id: "kg", code: "kg", name: "Kilogramo", symbol: "KG", kilograms: 1 }],
    orders: [
      makeOrder("ord-1", "c1", "02 SOS PRADO", 1),
      makeOrder("ord-2", "c2", "03 TUESDAY", 2),
    ],
    lines: [
      // Caso 1: Papa 2 ARROBA -> 22.5 KG (un cliente)
      makeLine({
        orderItemId: "papa-1",
        orderId: "ord-1",
        productId: "papa",
        productName: "PAPA HOLANDESA GRANDE",
        stockCurrent: 320,
        sourceLabel: "ARROBA",
        requestedQuantity: 2,
        requestedBaseQuantity: 22.5,
        basePerSourceQuantity: 11.25,
      }),
      // Caso 2a: Tomate 2 CAJA sin peso real aún (peso pendiente)
      makeLine({
        orderItemId: "tomate-1",
        orderId: "ord-1",
        productId: "tomate",
        productName: "TOMATE",
        stockCurrent: 90,
        sourceLabel: "CAJA",
        physicalMeasurementRequired: true,
        requestedQuantity: 2,
        requestedBaseQuantity: 0,
        basePerSourceQuantity: 0,
      }),
      // Caso 2b: Calabaza 2 CAJA ya pesada en Preparación (36 KG)
      makeLine({
        orderItemId: "calabaza-1",
        orderId: "ord-1",
        productId: "calabaza",
        productName: "CALABAZA",
        stockCurrent: 20,
        sourceLabel: "CAJA",
        physicalMeasurementRequired: true,
        requestedQuantity: 2,
        requestedBaseQuantity: 0,
        basePerSourceQuantity: 0,
        preparedQuantity: 2,
        preparedBaseQuantity: 36,
        preparationActualWeightKg: 36,
        preparationCheck: true,
      }),
      // Caso 3: Pimentón 5 UNIDAD -> 5 UNIDAD
      makeLine({
        orderItemId: "pim-1",
        orderId: "ord-1",
        productId: "pimenton",
        productName: "PIMENTÓN ROJO",
        stockCurrent: 12,
        baseUnitId: "unit-un",
        inventoryBaseUnitId: "unit-un",
        baseUnitSymbol: "UNIDAD",
        baseWeightFactorToKg: null,
        sourceLabel: "UNIDAD",
        requestedQuantity: 5,
        requestedBaseQuantity: 5,
        basePerSourceQuantity: 1,
      }),
      // Caso 11: Cebolla pedida en ARROBA por cliente 1 y KG por cliente 2 ("VARIAS")
      makeLine({
        orderItemId: "ceb-1",
        orderId: "ord-1",
        productId: "cebolla",
        productName: "CEBOLLA ROJA",
        stockCurrent: 10,
        sourceLabel: "ARROBA",
        requestedQuantity: 1,
        requestedBaseQuantity: 11.25,
        basePerSourceQuantity: 11.25,
      }),
      makeLine({
        orderItemId: "ceb-2",
        orderId: "ord-2",
        productId: "cebolla",
        productName: "CEBOLLA ROJA",
        stockCurrent: 10,
        sourceLabel: "KG",
        requestedQuantity: 4,
        requestedBaseQuantity: 4,
        basePerSourceQuantity: 1,
      }),
    ],
  };

  const model = buildMarketSheetModel(data);
  const byName = new Map(model.rows.map((r) => [r.productName, r]));

  const papa = byName.get("PAPA HOLANDESA GRANDE");
  assert.equal(papa.commercialUnitLabel, "ARROBA");
  assert.equal(papa.inventoryUnitSymbol, "KG");
  assert.equal(papa.provisionStatus, "ready");
  assert.equal(papa.requestedTotal, 22.5);
  assert.equal(papa.stockAvailable, 320);

  const tomate = byName.get("TOMATE");
  assert.equal(tomate.commercialUnitLabel, "CAJA");
  assert.equal(tomate.inventoryUnitSymbol, "KG");
  assert.equal(tomate.provisionStatus, "pending_weight");
  assert.equal(tomate.pendingWeightMeasurement, true);
  assert.equal(tomate.pendingWeightCommercialSummary, "2 CAJA");
  assert.equal(tomate.unitReviewRequired, false);
  assert.equal(tomate.requestedTotal, null);
  assert.equal(tomate.deliveredTotal, 0);
  assert.equal(tomate.pendingTotal, null);
  assert.equal(tomate.stockAvailable, 90);
  assert.equal(tomate.toProvision, null);

  const calabaza = byName.get("CALABAZA");
  assert.equal(calabaza.provisionStatus, "ready");
  assert.equal(calabaza.requestedTotal, 36);
  assert.equal(calabaza.toProvision, 16);

  const pimenton = byName.get("PIMENTÓN ROJO");
  assert.equal(pimenton.commercialUnitLabel, "UNIDAD");
  assert.equal(pimenton.inventoryUnitSymbol, "UNIDAD");
  assert.equal(pimenton.requestedTotal, 5);

  const cebolla = byName.get("CEBOLLA ROJA");
  assert.equal(cebolla.commercialUnitLabel, "VARIAS");
  assert.deepEqual(cebolla.commercialUnits, ["ARROBA", "KG"]);
  assert.equal(cebolla.inventoryUnitSymbol, "KG");
  assert.equal(cebolla.requestedTotal, 15.25);
  assert.equal(cebolla.toProvision, 5.25);

  // Verify Excel workbook output
  const buffer = await buildMarketWorkbook(model);
  const workbook = new ExcelJS.Workbook();
  await workbook.xlsx.load(buffer);
  const sheet = workbook.getWorksheet("Provisiones");
  assert.ok(sheet);

  const rowIndexFor = (name) => model.rows.findIndex((r) => r.productName === name) + 6;
  const tomateRow = rowIndexFor("TOMATE");
  const papaRow = rowIndexFor("PAPA HOLANDESA GRANDE");
  const cebollaRow = rowIndexFor("CEBOLLA ROJA");

  assert.equal(sheet.getCell(`C${papaRow}`).value, "ARROBA\nInv: KG");
  assert.equal(sheet.getCell(`H${papaRow}`).value, 22.5);
  assert.match(String(sheet.getCell(`H${papaRow}`).numFmt), /"KG"/);

  assert.equal(sheet.getCell(`C${tomateRow}`).value, "CAJA\nInv: KG");
  assert.equal(sheet.getCell(`H${tomateRow}`).value, "Peso pendiente (2 CAJA)");
  assert.equal(sheet.getCell(`I${tomateRow}`).value, 0);
  assert.equal(sheet.getCell(`J${tomateRow}`).value, "Peso pendiente");
  assert.equal(sheet.getCell(`K${tomateRow}`).value, 90);
  assert.equal(sheet.getCell(`L${tomateRow}`).value, "Peso pendiente");

  assert.equal(sheet.getCell(`C${cebollaRow}`).value, "VARIAS (ARROBA / KG)\nInv: KG");
  assert.equal(sheet.getCell(`H${cebollaRow}`).value, 15.25);
  assert.equal(sheet.getCell(`L${cebollaRow}`).value, 5.25);

  // Verify UI component includes pending weight & separate inventory unit labels
  const tableView = readFileSync("src/app/(private)/matriz-operativa/mercado/market-sheet-table.tsx", "utf8");
  assert.match(tableView, /Inv: \{row\.inventoryUnitSymbol\}/);
  assert.match(tableView, /Peso pendiente/);
});


test("matriz comercial separa KG, LIBRA y factores históricos; Excel conserva números", async () => {
  const lines = [
    makeLine({ orderItemId:"kg-a", requestedQuantity:2 }),
    makeLine({ orderItemId:"kg-b", orderId:"ord-2", requestedQuantity:3 }),
    makeLine({ orderItemId:"lb", sourceLabel:"LIBRA", requestedQuantity:4, basePerSourceQuantity:0.453592, requestedBaseQuantity:1.814368 }),
    makeLine({ orderItemId:"box-a", sourceLabel:"CAJA", presentationId:"box", requestedQuantity:2, basePerSourceQuantity:22.5, requestedBaseQuantity:45 }),
    makeLine({ orderItemId:"box-b", sourceLabel:"CAJA", presentationId:"box", requestedQuantity:1, basePerSourceQuantity:20, requestedBaseQuantity:20 }),
    makeLine({ orderItemId:"legacy-a", sourceLabel:"CAJA", requestedConversionValid:false }),
    makeLine({ orderItemId:"legacy-b", sourceLabel:"CAJA", requestedConversionValid:false }),
  ];
  const model=buildMarketSheetModel({ operationalDate:"2026-12-16",weightUnits:[],
    orders:[makeOrder("ord-1","c1","A",1),makeOrder("ord-2","c2","B",2)],lines });
  assert.equal(model.commercialRows.length,6);
  assert.deepEqual(model.commercialRows.find(row=>row.unit==="KG").quantities,[2,3]);
  assert.equal(model.commercialRows.find(row=>row.unit==="KG").total,5);
  assert.equal(model.commercialRows.find(row=>row.unit==="LIBRA").total,4);
  assert.equal(model.commercialRows.filter(row=>row.unit==="CAJA").length,4);
  const workbook=new ExcelJS.Workbook();await workbook.xlsx.load(await buildMarketWorkbook(model));
  const sheet=workbook.getWorksheet("Pedido comercial");assert.ok(sheet);
  const kgRow=model.commercialRows.findIndex(row=>row.unit==="KG")+3;
  assert.equal(sheet.getCell(kgRow,3).value,2);
  assert.equal(sheet.getCell(kgRow,4).value,3);
  assert.equal(sheet.getCell(kgRow,5).value,5);
  assert.ok(workbook.getWorksheet("Provisiones"),"physical summary remains available");
});
