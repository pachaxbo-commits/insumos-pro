import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const migration = readFileSync(
  new URL("../supabase/migrations/20261201100000_qb_deferred_unit_weight.sql", import.meta.url),
  "utf8",
);
const matrixData = readFileSync(
  new URL("../src/lib/operational-matrix/data.ts", import.meta.url),
  "utf8",
);
const orderData = readFileSync(
  new URL("../src/lib/qb-orders/data.ts", import.meta.url),
  "utf8",
);
const matrixUi = readFileSync(
  new URL("../src/components/operational-matrix/operational-matrix.tsx", import.meta.url),
  "utf8",
);

assert.match(migration, /physical_measurement_required boolean not null default false/);
assert.match(migration, /conversion_factor_to_base is null/);
assert.match(migration, /base_quantity is null/);
assert.match(migration, /controls_actual_weight/);
assert.match(migration, /di\.actual_weight_kg is null or di\.actual_weight_kg<=0/);
assert.match(migration, /delivered_base_quantity<=0/);
assert.match(migration, /commercial_quantity_snapshot/);
assert.match(matrixData, /physicalMeasurementRequired/);
assert.match(orderData, /physical_measurement_required/);
assert.match(matrixUi, /weightRequired \? "Peso real requerido"/);
assert.match(matrixUi, /actualWeightValue=/);

console.log("Deferred commercial-unit to physical-weight contract: PASS");
