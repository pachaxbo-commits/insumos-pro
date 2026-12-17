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

test("una tabla comercial conserva demanda sin depender del peso y exporta números", async () => {
  const lines = [
    makeLine({productId:"naranja", productName:"NARANJA", sourceLabel:"UNIDAD", requestedQuantity:10}),
    makeLine({orderItemId:"n2",orderId:"ord-2",productId:"naranja",productName:"NARANJA",sourceLabel:"UNIDAD",requestedQuantity:5}),
    makeLine({orderItemId:"papa",productId:"papa",productName:"PAPA HOLANDESA MEDIANA",sourceLabel:"ARROBA",requestedQuantity:2,requestedConversionValid:false,basePerSourceQuantity:0}),
    makeLine({orderItemId:"pim",productId:"pim",productName:"PIMENTÓN ROJO",sourceLabel:"UNIDAD",requestedQuantity:7,deliveredQuantity:3}),
    makeLine({orderItemId:"tkg",productId:"tomate",productName:"TOMATE",sourceLabel:"KG",requestedQuantity:5,stockCurrent:45,productColor:"#FFAAAA"}),
    makeLine({orderItemId:"tcaja",orderId:"ord-2",productId:"tomate",productName:"TOMATE",sourceLabel:"CAJA",requestedQuantity:2,deliveredQuantity:1,physicalMeasurementRequired:true,basePerSourceQuantity:0,stockCurrent:45,productColor:"#FFAAAA",requestedNote:"Maduro"}),
  ];
  const model=buildMarketSheetModel({operationalDate:"2026-12-17",weightUnits:[],orders:[makeOrder("ord-1","c1","A",1),makeOrder("ord-2","c2","B",2)],lines});
  const find=(name,unit)=>model.rows.find(r=>r.productName===name&&(!unit||r.unit===unit));
  assert.equal(model.rows.length,5);
  assert.deepEqual(find("NARANJA").quantities,[10,5]);
  assert.equal(find("NARANJA").requestedTotal,15);
  assert.equal(find("PAPA HOLANDESA MEDIANA").requestedTotal,2);
  assert.equal(find("PAPA HOLANDESA MEDIANA").stockAvailable,null);
  assert.equal(find("PIMENTÓN ROJO").pendingTotal,4);
  const kg=find("TOMATE","KG"),box=find("TOMATE","CAJA");
  assert.equal(kg.requestedTotal,5);assert.equal(box.requestedTotal,2);
  assert.equal(box.deliveredTotal,1);assert.equal(box.pendingTotal,1);
  assert.equal(box.stockAvailable,null);assert.equal(box.toProvision,null);
  assert.equal(kg.stockAvailable,45);assert.equal(kg.productColor,box.productColor);
  const workbook=new ExcelJS.Workbook();await workbook.xlsx.load(await buildMarketWorkbook(model));
  assert.equal(workbook.worksheets.length,1);
  const sheet=workbook.getWorksheet("Provisiones");assert.ok(sheet);
  const row=model.rows.indexOf(box)+6;
  assert.equal(sheet.getCell(row,3).value,"CAJA");
  assert.equal(sheet.getCell(row,6).value,2);
  assert.equal(sheet.getCell(row,7).value,"Maduro");
  assert.equal(sheet.getCell(row,8).value,2);
  assert.equal(sheet.getCell(row,8).alignment.horizontal,"center");
  const view=readFileSync("src/app/(private)/matriz-operativa/mercado/market-sheet-table.tsx","utf8");
  assert.doesNotMatch(view,/Pedido comercial|Resumen físico para almacén|Inv:|VARIAS/);
});

test("asigna una existencia compartida una sola vez y separa bases físicas independientes",()=>{
 const model=buildMarketSheetModel({operationalDate:"2026-12-17",weightUnits:[],orders:[makeOrder("ord-1","c1","A",1)],lines:[
  makeLine({orderItemId:"kg",requestedQuantity:5,stockCurrent:20}),
  makeLine({orderItemId:"arroba",sourceLabel:"ARROBA",requestedQuantity:2,basePerSourceQuantity:11.25,stockCurrent:20}),
  makeLine({orderItemId:"un",sourceLabel:"UNIDAD",requestedQuantity:3,baseUnitId:"unit-un",inventoryBaseUnitId:"unit-un",baseUnitSymbol:"UNIDAD",stockCurrent:7}),
 ]});
 const kg=model.rows.find(r=>r.unit==="KG"),a=model.rows.find(r=>r.unit==="ARROBA"),u=model.rows.find(r=>r.unit==="UNIDAD");
 assert.equal(kg.stockAvailable,5);assert.ok(Math.abs(a.stockAvailable*11.25-15)<0.00001);
 assert.equal(u.stockAvailable,7);
});
