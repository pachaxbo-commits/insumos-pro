export type GridCellCoords = {
  row: number;
  col: number;
};

export type GridNavigationKey =
  | "ArrowUp"
  | "ArrowDown"
  | "ArrowLeft"
  | "ArrowRight"
  | "Enter";

export type GridKeyContext = {
  key: string;
  shiftKey?: boolean;
  altKey?: boolean;
  ctrlKey?: boolean;
  metaKey?: boolean;
  targetTagName?: string;
  targetInputType?: string;
  selectionStart?: number | null;
  selectionEnd?: number | null;
  valueLength?: number;
  isEditing?: boolean;
};

export function clampGridCell(
  coords: GridCellCoords,
  rowCount: number,
  colCount: number,
): GridCellCoords {
  if (rowCount <= 0 || colCount <= 0) return { row: 0, col: 0 };
  return {
    row: Math.max(0, Math.min(rowCount - 1, coords.row)),
    col: Math.max(0, Math.min(colCount - 1, coords.col)),
  };
}

/**
 * Returns the next cell coordinates for spreadsheet-like arrow/Enter navigation,
 * or `null` if the key should be handled normally by the browser / input control.
 *
 * Rules:
 * - Never intercepts modified keys (Ctrl/Meta/Alt).
 * - ArrowUp / ArrowDown always move between rows (even on number inputs, preventing
 *   accidental value increments/decrements).
 * - ArrowLeft / ArrowRight move between columns when not actively editing text inside
 *   an input, OR when the cursor is at the boundary while not selecting text.
 * - On `<select>`, lets ArrowUp/ArrowDown stay native while editing; moves row/col when not.
 * - Enter moves one row down in the same column (Shift+Enter moves up) and never submits the form.
 */
export function resolveReceiptGridNavigation(
  current: GridCellCoords,
  rowCount: number,
  colCount: number,
  context: GridKeyContext,
): GridCellCoords | null {
  if (rowCount <= 0 || colCount <= 0) return null;
  if (context.ctrlKey || context.metaKey || context.altKey) return null;

  const tag = (context.targetTagName ?? "").toUpperCase();
  const isTextLikeInput = tag === "INPUT" && context.targetInputType !== "checkbox" && context.targetInputType !== "radio";
  const isSelect = tag === "SELECT";
  const isTextarea = tag === "TEXTAREA";

  if (isSelect && (context.key === "ArrowUp" || context.key === "ArrowDown")) {
    return null;
  }

  if (isTextarea) {
    return null;
  }

  if (context.key === "Enter") {
    const delta = context.shiftKey ? -1 : 1;
    return clampGridCell({ row: current.row + delta, col: current.col }, rowCount, colCount);
  }

  if (context.key === "ArrowUp") {
    return clampGridCell({ row: current.row - 1, col: current.col }, rowCount, colCount);
  }

  if (context.key === "ArrowDown") {
    return clampGridCell({ row: current.row + 1, col: current.col }, rowCount, colCount);
  }

  if (context.key === "ArrowLeft" || context.key === "ArrowRight") {
    if (isTextLikeInput && context.isEditing) {
      // Allow moving the caret freely inside the input when editing.
      // Only leave the input if caret is already at the edge (when selection API is available).
      const start = context.selectionStart;
      const end = context.selectionEnd;
      const len = context.valueLength ?? 0;
      const hasRange = typeof start === "number" && typeof end === "number";
      if (!hasRange) return null;
      if (start !== end) return null;
      if (context.key === "ArrowLeft" && start > 0) return null;
      if (context.key === "ArrowRight" && end < len) return null;
      // Number inputs do not reliably expose selectionStart in all browsers (returns null),
      // handled above by returning null when editing so typing isn't interrupted.
    }
    const delta = context.key === "ArrowLeft" ? -1 : 1;
    return clampGridCell({ row: current.row, col: current.col + delta }, rowCount, colCount);
  }

  return null;
}

export function gridCellId(row: number, col: number) {
  return `qb-receipt-cell-${row}-${col}`;
}
