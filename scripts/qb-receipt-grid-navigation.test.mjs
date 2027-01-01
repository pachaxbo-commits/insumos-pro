import test from "node:test";
import assert from "node:assert/strict";
import { clampGridCell, gridCellId, resolveReceiptGridNavigation } from "../src/lib/qb-receipts/grid-navigation.ts";

test("clampGridCell keeps navigation within table bounds", () => {
  assert.deepEqual(clampGridCell({ row: -1, col: 0 }, 5, 21), { row: 0, col: 0 });
  assert.deepEqual(clampGridCell({ row: 10, col: 30 }, 5, 21), { row: 4, col: 20 });
});

test("ArrowUp and ArrowDown navigate rows even on number inputs", () => {
  assert.deepEqual(
    resolveReceiptGridNavigation({ row: 1, col: 11 }, 5, 21, {
      key: "ArrowDown",
      targetTagName: "INPUT",
      targetInputType: "number",
      isEditing: true,
    }),
    { row: 2, col: 11 },
  );
  assert.deepEqual(
    resolveReceiptGridNavigation({ row: 1, col: 11 }, 5, 21, {
      key: "ArrowUp",
      targetTagName: "INPUT",
      targetInputType: "number",
      isEditing: true,
    }),
    { row: 0, col: 11 },
  );
});

test("ArrowLeft and ArrowRight do not interrupt caret movement while editing text input", () => {
  assert.equal(
    resolveReceiptGridNavigation({ row: 0, col: 20 }, 5, 21, {
      key: "ArrowLeft",
      targetTagName: "INPUT",
      targetInputType: "text",
      selectionStart: 3,
      selectionEnd: 3,
      valueLength: 8,
      isEditing: true,
    }),
    null,
  );
  assert.deepEqual(
    resolveReceiptGridNavigation({ row: 0, col: 20 }, 5, 21, {
      key: "ArrowLeft",
      targetTagName: "INPUT",
      targetInputType: "text",
      selectionStart: 0,
      selectionEnd: 0,
      valueLength: 8,
      isEditing: true,
    }),
    { row: 0, col: 19 },
  );
  // Number inputs returning null selectionStart let the user edit normally while focused
  assert.equal(
    resolveReceiptGridNavigation({ row: 0, col: 11 }, 5, 21, {
      key: "ArrowRight",
      targetTagName: "INPUT",
      targetInputType: "number",
      selectionStart: null,
      selectionEnd: null,
      isEditing: true,
    }),
    null,
  );
});

test("Enter moves vertically instead of submitting, Shift+Enter moves up", () => {
  assert.deepEqual(
    resolveReceiptGridNavigation({ row: 1, col: 6 }, 5, 21, {
      key: "Enter",
      targetTagName: "INPUT",
      targetInputType: "number",
    }),
    { row: 2, col: 6 },
  );
  assert.deepEqual(
    resolveReceiptGridNavigation({ row: 1, col: 6 }, 5, 21, {
      key: "Enter",
      shiftKey: true,
      targetTagName: "INPUT",
      targetInputType: "number",
    }),
    { row: 0, col: 6 },
  );
});

test("select dropdown keeps native ArrowUp/ArrowDown and modifiers bypass grid navigation", () => {
  assert.equal(
    resolveReceiptGridNavigation({ row: 0, col: 11 }, 5, 21, {
      key: "ArrowDown",
      targetTagName: "SELECT",
    }),
    null,
  );
  assert.equal(
    resolveReceiptGridNavigation({ row: 0, col: 11 }, 5, 21, {
      key: "ArrowDown",
      ctrlKey: true,
    }),
    null,
  );
  assert.equal(gridCellId(2, 5), "qb-receipt-cell-2-5");
});
