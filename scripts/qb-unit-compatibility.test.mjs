import assert from "node:assert/strict";
import test from "node:test";

import {
  classifyUnitPhysicalKind,
  evaluateOrderUnitCompatibility,
  evaluateStoredOrderLineCompatibility,
  resolveWeightFactorToKg,
} from "../src/lib/units/compatibility.ts";

const dimensionsById = new Map([
  ["dim-legacy", "legacy_dump"],
  ["dim-peso", "peso"],
  ["dim-unidad", "unidad"],
  ["dim-volumen", "volumen"],
]);

const makeUnit = (id, dimension_id, code, name, symbol, factor = 1, is_active = true) => ({
  id,
  dimension_id,
  code,
  name,
  symbol,
  conversion_factor_to_base: factor,
  is_active,
});

const units = [
  // Canonical peso
  makeUnit("u-kg", "dim-peso", "kg", "Kilogramo", "KG", 1),
  makeUnit("u-gr", "dim-peso", "gr", "Gramo", "GR", 0.001),
  makeUnit("u-lb", "dim-peso", "libra", "Libra", "LIBRA", 0.453592),
  makeUnit("u-oz", "dim-peso", "oz", "Onza", "OZ", 0.028349523),
  makeUnit("u-arroba", "dim-peso", "arroba", "Arroba", "ARROBA", 11.25),
  makeUnit("u-cuartilla", "dim-peso", "cuartilla", "Cuartilla", "CUARTILLA", 2.7),
  makeUnit("u-quintal", "dim-peso", "quintal", "Quintal", "QUINTAL", 45),
  // Canonical unidad
  makeUnit("u-unidad", "dim-unidad", "unidad", "Unidad", "UNIDAD", 1),
  makeUnit("u-caja", "dim-unidad", "caja", "Caja", "CAJA", 1),
  makeUnit("u-saco", "dim-unidad", "saco", "Saco", "SACO", 1),
  makeUnit("u-paquete", "dim-unidad", "paquete", "Paquete", "PAQUETE", 1),
  makeUnit("u-bolsa", "dim-unidad", "bolsa", "Bolsa", "BOLSA", 1),
  // Canonical volumen
  makeUnit("u-litro", "dim-volumen", "litro", "Litro", "LITRO", 1),
  // Legacy dump units from Production
  makeUnit("leg-kg", "dim-legacy", "legacy_1", "KG", "KG", 1),
  makeUnit("leg-unidad", "dim-legacy", "legacy_5", "UNIDAD", "UNIDAD", 1),
  makeUnit("leg-arroba", "dim-legacy", "legacy_6", "ARROBA", "ARROBA", 1),
  makeUnit("leg-bs", "dim-legacy", "legacy_7", "BS", "BS", 1),
  makeUnit("leg-libra", "dim-legacy", "legacy_9", "LIBRA", "LIBRA", 1),
  makeUnit("leg-caja", "dim-legacy", "legacy_14", "CAJA", "CAJA", 1),
  makeUnit("leg-cuartilla", "dim-legacy", "legacy_15", "CUARTILLA", "CUARTILLA", 1),
  makeUnit("leg-paquete", "dim-legacy", "legacy_17", "PAQUETE", "PAQUETE", 1),
  makeUnit("leg-litro", "dim-legacy", "legacy_19", "LITRO", "LITRO", 1),
  makeUnit("leg-galon", "dim-legacy", "legacy_20", "GALON", "GALON", 1),
  makeUnit("leg-saco", "dim-legacy", "legacy_21", "SACO", "SACO", 1),
  makeUnit("leg-onza", "dim-legacy", "legacy_23", "ONZA", "ONZA", 1),
  makeUnit("leg-gr", "dim-legacy", "legacy_29", "GRAMOS", "GR", 1),
];

const byId = new Map(units.map((u) => [u.id, u]));

test("Caso 1: ARROBA -> KG canónico y legacy resuelven 11.25 sin pedir medición extra", () => {
  for (const [baseId, sourceId] of [
    ["u-kg", "u-arroba"],
    ["leg-kg", "leg-arroba"],
    ["leg-kg", "u-arroba"],
    ["u-kg", "leg-arroba"],
  ]) {
    const res = evaluateOrderUnitCompatibility({
      baseUnit: byId.get(baseId),
      controlsActualWeight: false,
      sourceUnit: byId.get(sourceId),
      allUnits: units,
      dimensionsById,
    });
    assert.equal(res.valid, true);
    assert.equal(res.mode, "known_conversion");
    assert.equal(res.physicalMeasurementRequired, false);
    assert.equal(res.conversionFactorToBase, 11.25);
  }
  assert.equal(resolveWeightFactorToKg(byId.get("leg-onza"), units, dimensionsById), 0.028349523);
  assert.equal(resolveWeightFactorToKg(byId.get("leg-gr"), units, dimensionsById), 0.001);
});

test("Caso 2: CAJA, SACO, PAQUETE, UNIDAD -> KG con controlsActualWeight=true usan medición diferida", () => {
  for (const sourceId of ["u-caja", "u-saco", "u-paquete", "u-unidad", "leg-caja", "leg-saco", "leg-paquete", "leg-unidad"]) {
    for (const baseId of ["u-kg", "leg-kg"]) {
      const enabled = evaluateOrderUnitCompatibility({
        baseUnit: byId.get(baseId),
        controlsActualWeight: true,
        sourceUnit: byId.get(sourceId),
        allUnits: units,
        dimensionsById,
      });
      assert.equal(enabled.valid, true, `${sourceId} -> ${baseId}`);
      assert.equal(enabled.mode, "deferred_weight");
      assert.equal(enabled.physicalMeasurementRequired, true);
      assert.equal(enabled.conversionFactorToBase, null);

      const disabled = evaluateOrderUnitCompatibility({
        baseUnit: byId.get(baseId),
        controlsActualWeight: false,
        sourceUnit: byId.get(sourceId),
        allUnits: units,
        dimensionsById,
      });
      assert.equal(disabled.valid, false);
      assert.equal(disabled.mode, "missing_weight_control");
      assert.equal(disabled.errorCode, "QB_DEFERRED_WEIGHT_REQUIRES_CONTROL");
    }
  }
});

test("Caso 3: inventario en UNIDAD permite UNIDAD -> UNIDAD pero bloquea KG/ARROBA y CAJA sin presentación", () => {
  for (const [baseId, sourceId] of [["u-unidad", "u-unidad"], ["leg-unidad", "leg-unidad"], ["leg-unidad", "u-unidad"]]) {
    const ok = evaluateOrderUnitCompatibility({
      baseUnit: byId.get(baseId),
      controlsActualWeight: true,
      sourceUnit: byId.get(sourceId),
      allUnits: units,
      dimensionsById,
    });
    assert.equal(ok.valid, true);
    assert.equal(ok.mode, "known_conversion");
    assert.equal(ok.physicalMeasurementRequired, false);
    assert.equal(ok.conversionFactorToBase, 1);
  }

  // Weight requested on discrete inventory must be blocked
  const weightOnUnit = evaluateOrderUnitCompatibility({
    baseUnit: byId.get("leg-unidad"),
    controlsActualWeight: true,
    sourceUnit: byId.get("leg-kg"),
    allUnits: units,
    dimensionsById,
  });
  assert.equal(weightOnUnit.valid, false);
  assert.equal(weightOnUnit.errorCode, "QB_WEIGHT_ON_DISCRETE_INVENTORY");

  // CAJA on UNIDAD (even inside canonical dimension='unidad' where both have factor=1!) must require presentation
  for (const [baseId, sourceId] of [["u-unidad", "u-caja"], ["leg-unidad", "leg-caja"]]) {
    const boxOnUnit = evaluateOrderUnitCompatibility({
      baseUnit: byId.get(baseId),
      controlsActualWeight: true,
      sourceUnit: byId.get(sourceId),
      allUnits: units,
      dimensionsById,
    });
    assert.equal(boxOnUnit.valid, false);
    assert.equal(boxOnUnit.errorCode, "QB_CONTAINER_REQUIRES_PRESENTATION");
  }

  // With a configured presentation (e.g. Caja x 24 UNIDAD), CAJA -> UNIDAD converts cleanly
  const withPresentation = evaluateOrderUnitCompatibility({
    baseUnit: byId.get("u-unidad"),
    controlsActualWeight: false,
    presentation: {
      id: "pres-box-24",
      product_id: "prod-1",
      base_unit_id: "u-unidad",
      name: "Caja x 24",
      symbol: "CAJA24",
      conversion_factor_to_base: 24,
      allow_order: true,
      is_active: true,
    },
    allUnits: units,
    dimensionsById,
  });
  assert.equal(withPresentation.valid, true);
  assert.equal(withPresentation.mode, "known_conversion");
  assert.equal(withPresentation.conversionFactorToBase, 24);
});

test("Unidades monetarias y galón legacy sin equivalencia se rechazan sin inventar factores", () => {
  assert.equal(classifyUnitPhysicalKind(byId.get("leg-bs"), units, dimensionsById).kind, "currency");
  const bsBase = evaluateOrderUnitCompatibility({
    baseUnit: byId.get("leg-bs"),
    controlsActualWeight: false,
    sourceUnit: byId.get("leg-kg"),
    allUnits: units,
    dimensionsById,
  });
  assert.equal(bsBase.valid, false);
  assert.equal(bsBase.errorCode, "QB_CURRENCY_BASE_UNIT");

  const galonToLiter = evaluateOrderUnitCompatibility({
    baseUnit: byId.get("leg-litro"),
    controlsActualWeight: false,
    sourceUnit: byId.get("leg-galon"),
    allUnits: units,
    dimensionsById,
  });
  assert.equal(galonToLiter.valid, false);
});

test("Caso 4: diagnóstico exacto de pedidos históricos corruptos (PAPA 2 ARROBA=2 KG y TOMATE 2 CAJA=2 KG)", () => {
  const papaHistorical = evaluateStoredOrderLineCompatibility({
    requestedQuantity: 2,
    requestedBaseQuantity: 2,
    storedFactor: 1,
    storedPhysicalMeasurementRequired: false,
    sourceLabel: "ARROBA",
    baseUnitSymbol: "KG",
    baseUnit: byId.get("leg-kg"),
    sourceUnit: byId.get("leg-arroba"),
    presentationId: null,
    controlsActualWeight: false,
    allUnits: units,
    dimensionsById,
  });
  assert.equal(papaHistorical.valid, false);
  assert.equal(papaHistorical.repairMode, "known_conversion");
  assert.equal(papaHistorical.expectedFactor, 11.25);
  assert.equal(papaHistorical.expectedBaseQuantity, 22.5);
  assert.equal(papaHistorical.baseWeightFactorToKg, 1);

  const papaRepaired = evaluateStoredOrderLineCompatibility({
    requestedQuantity: 2,
    requestedBaseQuantity: 22.5,
    storedFactor: 11.25,
    storedPhysicalMeasurementRequired: false,
    sourceLabel: "ARROBA",
    baseUnitSymbol: "KG",
    baseUnit: byId.get("leg-kg"),
    sourceUnit: byId.get("leg-arroba"),
    presentationId: null,
    controlsActualWeight: false,
    allUnits: units,
    dimensionsById,
  });
  assert.equal(papaRepaired.valid, true);
  assert.equal(papaRepaired.basePerSourceQuantity, 11.25);

  const tomateHistorical = evaluateStoredOrderLineCompatibility({
    requestedQuantity: 2,
    requestedBaseQuantity: 2,
    storedFactor: 1,
    storedPhysicalMeasurementRequired: false,
    sourceLabel: "CAJA",
    baseUnitSymbol: "KG",
    baseUnit: byId.get("leg-kg"),
    sourceUnit: byId.get("leg-caja"),
    presentationId: null,
    controlsActualWeight: true,
    allUnits: units,
    dimensionsById,
  });
  assert.equal(tomateHistorical.valid, false);
  assert.equal(tomateHistorical.repairMode, "deferred_weight");

  const tomateDeferred = evaluateStoredOrderLineCompatibility({
    requestedQuantity: 2,
    requestedBaseQuantity: null,
    storedFactor: null,
    storedPhysicalMeasurementRequired: true,
    sourceLabel: "CAJA",
    baseUnitSymbol: "KG",
    baseUnit: byId.get("leg-kg"),
    sourceUnit: byId.get("leg-caja"),
    presentationId: null,
    controlsActualWeight: true,
    allUnits: units,
    dimensionsById,
  });
  assert.equal(tomateDeferred.valid, true);
  assert.equal(tomateDeferred.physicalMeasurementRequired, true);
  assert.equal(tomateDeferred.baseWeightFactorToKg, 1);
});


test("recorded commercial labels have no physical factor and cannot convert into count inventory",()=>{
 const label=makeUnit("commercial-saco","dim-commercial","commercial_label","SACO","SACO",1);
 const dimensions=new Map([...dimensionsById,["dim-commercial","comercial"]]);
 const catalog=[...units,label];
 assert.equal(resolveWeightFactorToKg(label,catalog,dimensions),null);
 const input={productId:"p",baseUnit:byId.get("u-kg"),sourceUnit:label,presentation:null,controlsActualWeight:true,allUnits:catalog,dimensionsById:dimensions};
 const mass=evaluateOrderUnitCompatibility(input);
 assert.equal(mass.valid,true);assert.equal(mass.physicalMeasurementRequired,true);
 const count=evaluateOrderUnitCompatibility({...input,baseUnit:byId.get("u-unidad")});
 assert.equal(count.valid,false);
});
