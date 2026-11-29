import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const migration = readFileSync("supabase/migrations/20261129110000_qb_audited_warehouse_purchase_rectification.sql", "utf8");
const sourceOrderMigration = readFileSync("supabase/migrations/20261129112000_qb_purchase_rectification_source_order.sql", "utf8");
const action = readFileSync("src/lib/warehouse-purchases/actions.ts", "utf8");
const table = readFileSync("src/app/(private)/ingresos/compras-almacen/warehouse-purchase-table.tsx", "utf8");
const contract = readFileSync("supabase/tests/qb_warehouse_purchase_rectification_rollback.sql", "utf8");

test("confirmed purchase rectification is administrator-only, transactional, audited, and idempotent", () => {
  assert.match(migration, /create or replace function public\.rectify_qb_confirmed_warehouse_purchase/);
  assert.match(migration, /profile\.is_active\s+and profile\.role in \('admin', 'administrador'\)/);
  assert.match(migration, /idempotency_key uuid not null unique/);
  assert.match(migration, /request_fingerprint/);
  assert.match(migration, /for update/);
  assert.match(migration, /insert into public\.audit_logs/);
  assert.match(migration, /qb\.purchase_rectification_id/);
  assert.match(migration, /on delete restrict deferrable initially deferred/);
});

test("rectification compensates stock/FIFO and blocks unsafe downstream dependencies", () => {
  assert.match(migration, /insert into public\.inventory_movements[\s\S]*'ajuste'[\s\S]*purchase_rectification_id/);
  assert.match(migration, /insert into public\.inventory_lot_writeoffs/);
  assert.match(migration, /movement_role, movement_quantity, purchase_rectification_id/);
  assert.match(migration, /QB_PURCHASE_FIFO_DEPENDENCY/);
  assert.match(migration, /qb_same_day_reconciliation_allocations/);
  assert.match(migration, /QB_PURCHASE_RECONCILIATION_PENDING/);
  assert.match(migration, /QB_PURCHASE_ISSUED_RECEIPT_DEPENDENCY/);
  assert.match(migration, /QB_PURCHASE_RECEIPT_DRAFT_DEPENDENCY/);
  assert.match(migration, /QB_PURCHASE_CONFIRMED_LINE_EDIT_BLOCKED/);
  assert.doesNotMatch(migration, /delete\s+from\s+public\.inventory_movements/i);
  assert.doesNotMatch(migration, /delete\s+from\s+public\.qb_merchandise_receipt_movements/i);
});

test("replacement FIFO source gets deterministic ordering even inside one transaction", () => {
  assert.match(sourceOrderMigration, /movement_role = 'purchase_rectification'/);
  assert.match(sourceOrderMigration, /new.created_at := clock_timestamp()/);
  assert.match(sourceOrderMigration, /before insert on public.qb_merchandise_receipt_movements/);
});

test("server action checks administrator role and the warehouse purchase UI exposes the audit flow", () => {
  assert.match(action, /rectifyConfirmedWarehousePurchaseAction/);
  assert.match(action, /auth\.user\.role !== "administrador"/);
  assert.match(action, /rectify_qb_confirmed_warehouse_purchase/);
  assert.match(table, /Rectificar con auditoría/);
  assert.match(table, /Motivo obligatorio/);
  assert.match(table, /crypto\.randomUUID\(\)/);
  assert.match(action, /Compra rectificada/);
});

test("PostgreSQL contract covers success, compensation, idempotency, permissions, and consumed lot rejection", () => {
  assert.match(contract, /confirm_qb_warehouse_purchase_draft/);
  assert.match(contract, /rectify_qb_confirmed_warehouse_purchase/);
  assert.match(contract, /Idempotent retry did not return the original event/);
  assert.match(contract, /Non-administrator rectification unexpectedly succeeded/);
  assert.match(contract, /Partially consumed lot was allowed/);
  assert.match(contract, /Fully consumed lot was allowed/);
  assert.match(contract, /QB_PURCHASE_RECTIFICATION_CONFLICT/);
  assert.match(contract, /ROLLBACK;/i);
});
