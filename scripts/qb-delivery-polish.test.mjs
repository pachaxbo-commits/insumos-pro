import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { runInNewContext } from "node:vm";
import ts from "typescript";

const read = (path) => readFileSync(path, "utf8");
const matrix = read("src/components/operational-matrix/operational-matrix.tsx");
const lineState = read("src/lib/operational-matrix/line-state.ts");
const migration = read("supabase/migrations/20260918010000_qb_optional_actual_weight.sql");
const optionalDelivery = read("supabase/migrations/20261007130000_qb_optional_delivery_weight.sql");
const externalReceipts = read("supabase/migrations/20261007150000_qb_external_delivery_receipts.sql");

test("todos los productos muestran cantidad y peso sin depender de la bandera del catálogo", () => {
  assert.equal((matrix.match(/<MeasuredQuantityEditor/g) ?? []).length, 3);
  assert.doesNotMatch(matrix, /controlsActualWeight \? \(\s*<MeasuredQuantityEditor/);
  assert.match(matrix, /actualWeightKg: line\.preparationActualWeightKg,/);
  assert.match(matrix, /actualWeightKg: line\.deliveryActualWeightKg,/);
  assert.match(matrix, /line\.deliveryActualWeightKg !== null\s*\?/);
});

test("entrega sugiere peso de preparación solo para una entrega nueva sin confirmar", () => {
  const js = ts.transpileModule(lineState, {
    compilerOptions: { module: ts.ModuleKind.CommonJS },
  }).outputText;
  const exported = {};
  runInNewContext(js, { exports: exported });
  const base = {
    preparedAt: "saved", preparationCheck: true, preparedQuantity: 5,
    preparedBaseQuantity: 5, preparationDisplayUnitId: "kg",
    preparationActualWeightKg: 0.416, deliveredAt: null, deliveryVersion: 0,
    deliveredQuantity: 0, deliveredBaseQuantity: 0, deliveryDisplayUnitId: null,
    deliveryActualWeightKg: null, deliveryCheck: false,
  };
  const suggested = exported.applyAutomaticDeliveryValues([base])[0];
  assert.equal(suggested.deliveredQuantity, 5);
  assert.equal(suggested.deliveryDisplayUnitId, "kg");
  assert.equal(suggested.deliveryActualWeightKg, 0.416);
  assert.equal(suggested.deliveryCheck, false);
  assert.equal(exported.applyAutomaticDeliveryValues([{ ...base, preparedQuantity: 0 }])[0].deliveredQuantity, 0);
  assert.equal(exported.applyAutomaticDeliveryValues([{ ...base, deliveredAt: "saved", deliveredQuantity: 3 }])[0].deliveredQuantity, 3);
});

test("Entrega muestra la cobertura preparada por cantidad comercial sin marcar su propio check", () => {
  assert.match(matrix, /compareCommercialCoverage\(line\.requestedQuantity,/);
  assert.match(matrix, /baseUnitSymbol: line\.sourceLabel/);
  assert.match(matrix, /<CustomerChecks lines=\{customerLines\} stage=\{stage\}/);
  const deliveryCheckCell = matrix.slice(matrix.indexOf("Verificación física de Entrega"), matrix.indexOf("<PreparedMeasurementDisplay", matrix.indexOf("Verificación física de Entrega")));
  assert.doesNotMatch(deliveryCheckCell, /CoverageStatus|ENTREGA PENDIENTE/);
  assert.match(matrix, /label=\{`Verificación física de Entrega \$\{line\.productName\}`\}/);
  assert.match(matrix, /checked=\{hasDeliveryCheck\(line\)\}/);
  assert.match(matrix, /onChange=\{onToggleMissingDeliveryCheck\}/);
});

test("SQL acepta peso manual, conserva auditoría y no modifica el catálogo ni recibos anteriores", () => {
  assert.doesNotMatch(migration, /update public\.products|update public\.qb_receipt_lines/i);
  assert.doesNotMatch(migration, /and product\.controls_actual_weight/);
  assert.match(migration, /v_controls_actual_weight or p_actual_weight_kg is not null/);
  assert.match(migration, /public\.save_qb_matrix_delivery_item_with_weight_v1/);
  assert.match(migration, /v_effective_weight < v_preparation_item\.actual_weight_kg/);
  assert.match(migration, /replayed[\s\S]*return v_result;[\s\S]*update public\.qb_order_delivery_items/);
  assert.match(migration, /v_effective_weight is not null and v_price_unit_kg_factor is not null/);
  assert.match(migration, /new\.pricing_unit_id := v_price_unit_id/);
});

test("hoja de compras tiene destino directo y costos permanece en el recibo", () => {
  const sidebar = read("src/components/layout/app-sidebar.tsx");
  const receipts = read("src/components/qb-receipts/qb-receipts-management.tsx");
  const market =
    read("src/app/(private)/matriz-operativa/mercado/page.tsx") +
    read("src/app/(private)/matriz-operativa/mercado/market-sheet-table.tsx");
  assert.match(sidebar, /href="\/matriz-operativa\/mercado"/);
  assert.doesNotMatch(sidebar, /href="\/recibos\?section=borradores"/);
  assert.doesNotMatch(receipts, /Las 2 tablas solicitadas|Tabla 1 ·|Tabla 2 ·/);
  assert.match(receipts, /TabsTrigger value="costos"/);
  assert.match(market, /name="date"/);
  assert.doesNotMatch(market, /Comercial \/ Inv\.|Pedido comercial|Inv:/);
  assert.match(market, /row\.commercialUnitLabel/);
  assert.match(market, /A PROVISIONAR/);
  assert.doesNotMatch(market, /COSTO DE PROVISIÓN/);
  assert.match(market, /model\.customerLineCounts/);
  assert.match(market, /model\.totalLineCount/);
  assert.doesNotMatch(market, /rows\.reduce\(\(sum, row\) => sum \+ row\.total/);
});

test("peso medido sigue opcional y las líneas externas llegan al recibo", () => {
  assert.match(optionalDelivery, /v_effective_weight := p_actual_weight_kg/);
  assert.doesNotMatch(optionalDelivery, /Entrega debe registrar el peso real/);
  assert.doesNotMatch(matrix, /preparationActualWeightKg:\s*requestedWeightInKilograms/);
  assert.match(externalReceipts, /movement\.delivered_base_quantity > 0/);
  assert.doesNotMatch(externalReceipts, /and item\.status in \('completo', 'parcial'\)/);
});
