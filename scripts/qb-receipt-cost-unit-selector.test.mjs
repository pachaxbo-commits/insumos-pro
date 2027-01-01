import test from "node:test";
import assert from "node:assert/strict";
import {
  convertReceiptCostRate,
  costBaseUnitFromEnteredRate,
  getReceiptCostUnitOptions,
  resolveWeightFactorFromSymbol,
} from "../src/lib/qb-receipts/cost-unit-selector.ts";

const weightUnits = [
  { id: "u-kg", name: "Kilogramo", symbol: "KG", code: "kg", conversionFactorToBase: 1 },
  { id: "u-lb", name: "Libra", symbol: "LIBRA", code: "libra", conversionFactorToBase: 0.453592 },
  { id: "u-arr", name: "Arroba", symbol: "ARROBA", code: "arroba", conversionFactorToBase: 11.25 },
  { id: "u-cua", name: "Cuartilla", symbol: "CUARTILLA", code: "cuartilla", conversionFactorToBase: 2.7 },
  { id: "u-qq", name: "Quintal", symbol: "QUINTAL", code: "quintal", conversionFactorToBase: 45 },
];

test("resolveWeightFactorFromSymbol maps unambiguous legacy weight symbols only", () => {
  assert.equal(resolveWeightFactorFromSymbol("KG", weightUnits), 1);
  assert.equal(resolveWeightFactorFromSymbol("LIBRA", weightUnits), 0.453592);
  assert.equal(resolveWeightFactorFromSymbol("ARROBA", weightUnits), 11.25);
  assert.equal(resolveWeightFactorFromSymbol("UNIDAD", weightUnits), null);
  assert.equal(resolveWeightFactorFromSymbol("CAJA", weightUnits), null);
  assert.equal(resolveWeightFactorFromSymbol("SACO", weightUnits), null);
});

test("Bs/KG converts to Bs/ARROBA (5 -> 56.25) and Bs/LIBRA (5 -> 2.26796) without altering total cost", () => {
  const line = {
    deliveredBaseQuantity: 20, // 1 caja = 20 KG = Bs 100
    baseUnitSymbol: "KG",
    baseUnitKgFactor: 1,
    actualWeightKilograms: null,
  };
  const options = getReceiptCostUnitOptions(line, weightUnits);
  const kg = options.find((o) => o.symbol === "KG");
  const arroba = options.find((o) => o.symbol === "ARROBA");
  const libra = options.find((o) => o.symbol === "LIBRA");
  assert.ok(kg && arroba && libra);

  assert.equal(convertReceiptCostRate({ rate: 5, fromUnit: kg, toUnit: arroba }), "56.25");
  assert.equal(convertReceiptCostRate({ rate: 56.25, fromUnit: arroba, toUnit: kg }), "5");
  assert.equal(convertReceiptCostRate({ rate: 5, fromUnit: kg, toUnit: libra }), "2.26796");

  // Economic total stays Bs 100 whether entered as 5 Bs/KG or 56.25 Bs/ARROBA
  const fromArroba = costBaseUnitFromEnteredRate({ enteredRate: 56.25, selectedUnit: arroba, line });
  assert.ok(fromArroba);
  assert.equal(fromArroba.costBaseUnit, "5");
  assert.equal(fromArroba.costTotalInput, "100");
  assert.equal(fromArroba.costBasis, "commercial_unit");
  assert.equal(fromArroba.costReferenceUnitSymbol, "ARROBA");
});

test("non-weight UNIDAD line with documented actualWeightKilograms offers KG/LIBRA/ARROBA", () => {
  // Pimentón Verde case: 20 UNIDAD, 3.628736 KG, FIFO total 13.3333334 (0.66666667 Bs/UNIDAD)
  const line = {
    deliveredBaseQuantity: 20,
    baseUnitSymbol: "UNIDAD",
    baseUnitKgFactor: null,
    actualWeightKilograms: 3.628736,
  };
  const options = getReceiptCostUnitOptions(line, weightUnits);
  const unitOpt = options.find((o) => o.symbol === "UNIDAD");
  const kgOpt = options.find((o) => o.symbol === "KG");
  const arrobaOpt = options.find((o) => o.symbol === "ARROBA");
  assert.ok(unitOpt && kgOpt && arrobaOpt);

  const perKg = convertReceiptCostRate({ rate: "0.66666667", fromUnit: unitOpt, toUnit: kgOpt });
  const backToUnit = convertReceiptCostRate({ rate: perKg, fromUnit: kgOpt, toUnit: unitOpt });
  assert.ok(Math.abs(Number(backToUnit) - 0.66666667) < 1e-6);

  // Entering Bs 5/KG on 20 UNIDAD weighing 3.628736 KG records basis = actual_weight
  const entered = costBaseUnitFromEnteredRate({ enteredRate: 5, selectedUnit: kgOpt, line });
  assert.ok(entered);
  assert.equal(entered.costBasis, "actual_weight");
  assert.equal(entered.costReferenceUnitSymbol, "KG");
  assert.equal(entered.costTotalInput, "18.14368");
  assert.ok(Math.abs(Number(entered.costBaseUnit) * 20 - 18.14368) < 1e-6);
});

test("non-weight UNIDAD line without documented weight exposes only Bs/UNIDAD", () => {
  // Naranja case: 50 UNIDAD, no weight recorded
  const line = {
    deliveredBaseQuantity: 50,
    baseUnitSymbol: "UNIDAD",
    baseUnitKgFactor: null,
    actualWeightKilograms: null,
  };
  const options = getReceiptCostUnitOptions(line, weightUnits);
  assert.equal(options.length, 1);
  assert.equal(options[0].label, "Bs/UNIDAD");
});
