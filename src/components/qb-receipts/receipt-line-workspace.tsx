"use client";

import { Fragment, useActionState, useMemo, useState } from "react";
import Link from "next/link";
import Decimal from "decimal.js";
import { ChevronDown, ChevronRight, RefreshCw, Search } from "lucide-react";
import { Dialog, DialogContent, DialogTitle, DialogDescription } from "@/components/ui/dialog";
import {
  overrideQbReceiptFifoCostAction,
  refreshQbDraftReceiptCostsAction,
  resolveQbReceiptPresentationTariffAction,
  setQbReceiptLinePricingAction,
} from "@/lib/qb-receipts/actions";
import {
  convertReceiptCostRate,
  costBaseUnitFromEnteredRate,
  formatDisplayCostRate,
  getReceiptCostUnitOptions,
  type ReceiptCostUnitOption,
  type ReceiptWeightUnit,
} from "@/lib/qb-receipts/cost-unit-selector";
import {
  gridCellId,
  resolveReceiptGridNavigation,
  type GridCellCoords,
} from "@/lib/qb-receipts/grid-navigation";
import {
  calculateReceiptLine,
  receiptReferenceAmounts,
  isUnconfirmedDefaultReceiptCost,
  sumReceiptAmounts,
} from "@/lib/qb-receipts/line-pricing";
import {
  formatReceiptActualWeight,
  formatReceiptCommercialQuantity,
} from "@/lib/qb-receipts/line-display";
import type { QbReceipt, QbReceiptComparisonUnit, QbReceiptLine } from "@/types/qb-receipts";

type Draft = {
  /** Always stored in the line's canonical baseUnit (Bs/baseUnit) for exact submission. */
  cost: string;
  distance: string;
  exigency: string;
  weather: string;
  extraordinary: string;
  notes: string;
  costTouched?: boolean;
  /** Optional unit metadata when user typed a tariff in a non-base unit. */
  costUnitId?: string;
};

const COLUMNS = [
  { key: "n", label: "N°", width: "w-[42px] min-w-[42px] max-w-[42px]" },
  { key: "code", label: "Código", width: "w-[88px] min-w-[88px] max-w-[88px]" },
  { key: "product", label: "Producto", width: "w-[180px] min-w-[180px] max-w-[180px]" },
  { key: "ud", label: "UD", width: "w-[68px] min-w-[68px] max-w-[68px]" },
  { key: "commercial", label: "Cantidad comercial", width: "w-[116px] min-w-[116px] max-w-[116px]" },
  { key: "weight", label: "Peso real", width: "w-[130px] min-w-[130px] max-w-[130px]" },
  { key: "dist", label: "Dist. %", width: "min-w-[74px]" },
  { key: "exig", label: "Exig. %", width: "min-w-[74px]" },
  { key: "weather", label: "Clima %", width: "min-w-[74px]" },
  { key: "extra", label: "Extra. %", width: "min-w-[74px]" },
  { key: "factorTotal", label: "Factor total %", width: "min-w-[86px]" },
  { key: "costRate", label: "Tarifa de costo", width: "min-w-[235px]" },
  { key: "costArroba", label: "Costo ref. / @", width: "min-w-[118px]" },
  { key: "lastSale", label: "Última venta al cliente", width: "min-w-[155px]" },
  { key: "saleRate", label: "Tarifa de venta", width: "min-w-[125px]" },
  { key: "saleArroba", label: "Precio ref. / @", width: "min-w-[125px]" },
  { key: "costTotal", label: "Costo total Bs", width: "min-w-[105px]" },
  { key: "saleTotal", label: "Venta total Bs", width: "min-w-[110px]" },
  { key: "profit", label: "Utilidad Bs", width: "min-w-[100px]" },
  { key: "unitProfit", label: "Utilidad Bs/UD", width: "min-w-[105px]" },
  { key: "notes", label: "Observación", width: "min-w-[130px]" },
] as const;

const COL_COUNT = COLUMNS.length;

function stickyHeaderClass(colIndex: number) {
  const base = "sticky top-0 z-20 border-b border-r border-slate-200 bg-slate-100 whitespace-nowrap px-2 py-2 font-semibold";
  if (colIndex === 0) return `${base} md:left-0 md:z-30 lg:left-0`;
  if (colIndex === 1) return `${base} lg:left-[42px] lg:z-30`;
  if (colIndex === 2) return `${base} left-0 z-30 md:left-[42px] lg:left-[130px] shadow-[2px_0_4px_-2px_rgba(15,23,42,0.1)] md:shadow-[2px_0_4px_-2px_rgba(15,23,42,0.1)] lg:shadow-none`;
  if (colIndex === 3) return `${base} lg:left-[310px] lg:z-30`;
  if (colIndex === 4) return `${base} lg:left-[378px] lg:z-30`;
  if (colIndex === 5) return `${base} lg:left-[494px] lg:z-30 lg:border-r-2 lg:border-r-slate-400 lg:shadow-[3px_0_6px_-2px_rgba(15,23,42,0.14)]`;
  return base;
}

function stickyCellClass(colIndex: number) {
  const base = "border-b border-r border-slate-200";
  if (colIndex === 0) return `${base} md:sticky md:left-0 md:z-10 md:bg-white lg:left-0`;
  if (colIndex === 1) return `${base} lg:sticky lg:left-[42px] lg:z-10 lg:bg-white`;
  if (colIndex === 2) return `${base} sticky left-0 z-10 bg-white md:left-[42px] lg:left-[130px] shadow-[2px_0_4px_-2px_rgba(15,23,42,0.08)] lg:shadow-none`;
  if (colIndex === 3) return `${base} lg:sticky lg:left-[310px] lg:z-10 lg:bg-white`;
  if (colIndex === 4) return `${base} lg:sticky lg:left-[378px] lg:z-10 lg:bg-white`;
  if (colIndex === 5) return `${base} lg:sticky lg:left-[494px] lg:z-10 lg:bg-white lg:border-r-2 lg:border-r-slate-400 lg:shadow-[3px_0_6px_-2px_rgba(15,23,42,0.12)]`;
  return base;
}

const money = (value: number | string | null) =>
  value === null
    ? "—"
    : new Intl.NumberFormat("es-BO", {
        minimumFractionDigits: 2,
        maximumFractionDigits: 2,
      }).format(Number(value));
const qty = (value: number | null | undefined) =>
  value == null ? "0" : new Intl.NumberFormat("es-BO", { maximumFractionDigits: 4 }).format(value);
const actualWeight = (line: QbReceiptLine) => formatReceiptActualWeight(line);
const commercialQuantity = (line: QbReceiptLine) => formatReceiptCommercialQuantity(line);

function formatDraftCost(value: string | null) {
  if (value === null || value.trim() === "") return null;
  try {
    return new Decimal(value).toString();
  } catch {
    return value;
  }
}

function needsLegacyCostReview(line: QbReceiptLine) {
  return !line.salePriceIndependentSnapshot && line.costSource === "purchase_snapshot" &&
    !line.costRuleId && line.purchaseCostTotal === null && line.costBaseUnitSnapshot !== null &&
    line.purchaseCostReferenceValue === Number(line.costBaseUnitSnapshot) &&
    Boolean(line.purchaseCostReferenceUnitSymbol &&
      line.purchaseCostReferenceUnitSymbol.trim().toUpperCase() !== line.baseUnitSymbol.trim().toUpperCase());
}

function initialDraft(line: QbReceiptLine, editable: boolean): Draft {
  const knownCost = !editable || (line.costSource !== null && line.costSource !== "purchase_snapshot")
    ? formatDraftCost(line.costBaseUnitSnapshot)
    : null;
  return {
    cost: knownCost ?? (editable ? "0" : ""),
    distance: String(line.distanceFactorPercent),
    exigency: String(line.exigencyFactorPercent),
    weather: String(line.weatherFactorPercent),
    extraordinary: String(line.extraordinaryFactorPercent),
    notes: line.notes ?? "",
  };
}

function linePreview(line: QbReceiptLine, draft: Draft, issuedSnapshot = false) {
  const commercialTariffUnit = line.commercialTariffUnitSnapshot;
  if (issuedSnapshot && line.costBaseUnitSnapshot !== null
    && line.costTotalPrecise !== null && line.saleTotalPrecise !== null
    && line.profitTotalPrecise !== null) {
    const quantity = new Decimal(line.deliveredBaseQuantity);
    const saleTotal = new Decimal(line.saleTotalPrecise);
    const profitTotal = new Decimal(line.profitTotalPrecise);
    return {
      factorTotalPct: new Decimal(line.distanceFactorPercent).plus(line.exigencyFactorPercent)
        .plus(line.weatherFactorPercent).plus(line.extraordinaryFactorPercent).toString(),
      costBaseUnit: line.costBaseUnitSnapshot,
      unitSale: commercialTariffUnit ? String(line.finalUnitPrice ?? 0) : quantity.isZero() ? "0" : saleTotal.div(quantity).toString(),
      unitProfit: line.profitUnitPrecise ?? (quantity.isZero() ? "0" : profitTotal.div(quantity).toString()),
      costTotal: line.costTotalPrecise,
      saleTotal: line.saleTotalPrecise,
      profitTotal: line.profitTotalPrecise,
    };
  }
  if (issuedSnapshot) return null;
  if (isUnconfirmedDefaultReceiptCost({
    cost: draft.cost,
    costTouched: Boolean(draft.costTouched),
    costBaseUnitSnapshot: line.costBaseUnitSnapshot,
    suggestedCostBaseUnit: line.suggestedCostBaseUnit,
  })) return null;
  const costValue = draft.cost;
  if (costValue.trim() === "") return null;
  try {
    const factors = {
      distance: draft.distance,
      exigency: draft.exigency,
      weather: draft.weather,
      extraordinary: draft.extraordinary,
    };
    let fixedSaleTotal = line.inputMode === "amount_bs" ? line.fixedLineAmount : null;
    let commercialUnitSale: Decimal | null = null;
    if (commercialTariffUnit) {
      if (line.basePriceUsed === null || line.commercialQuantitySnapshot === null) return null;
      commercialUnitSale = new Decimal(line.basePriceUsed).times(
        Decimal.sum(...Object.values(factors)).div(100).plus(1),
      ).toDecimalPlaces(4);
      fixedSaleTotal = commercialUnitSale.times(line.commercialQuantitySnapshot).toNumber();
    }
    const preview = calculateReceiptLine({
      quantity: line.deliveredBaseQuantity,
      costBaseUnit: costValue,
      factors,
      fixedSaleTotal,
    });
    return commercialUnitSale ? { ...preview, unitSale: commercialUnitSale.toString() } : preview;
  } catch {
    return null;
  }
}

function toWeightUnits(comparisonUnits: QbReceiptComparisonUnit[] = []): ReceiptWeightUnit[] {
  return comparisonUnits
    .filter((u) => typeof u.conversionFactorToBase === "number" && Number.isFinite(u.conversionFactorToBase) && u.conversionFactorToBase > 0)
    .map((u) => ({
      id: u.id,
      name: u.name,
      symbol: u.symbol,
      code: u.code,
      conversionFactorToBase: u.conversionFactorToBase!,
    }));
}

function costSourceLabel(line: QbReceiptLine): string {
  if (line.costSource === "fifo") return `Costo FIFO (${line.fifoLotCount === 1 ? "1 lote" : `${line.fifoLotCount ?? 0} lotes`})`;
  if (line.costSource === "purchase_reference") return "Referencia de compra del mismo día";
  if (line.costSource === "manual") return "Tarifa manual";
  if (line.costSource === "purchase_snapshot") return "Referencia de compra excluida";
  if (line.costSource === "configured_rule") return "Regla configurada";
  return "Pendiente";
}

function resolveDefaultDisplayUnitId(
  line: QbReceiptLine,
  options: readonly ReceiptCostUnitOption[],
): string {
  if (line.costBasisSnapshot === "actual_weight" && line.costReferenceUnitSymbolSnapshot) {
    const targetSymbol = line.costReferenceUnitSymbolSnapshot.trim().toUpperCase();
    const matched = options.find((opt) => opt.symbol.trim().toUpperCase() === targetSymbol);
    if (matched) return matched.id;
  }
  return options[0]?.id ?? `base:${line.baseUnitSymbol}`;
}

function PendingPresentationTariff({ receiptId, line }: { receiptId: string; line: QbReceiptLine }) {
  const [state, action, pending] = useActionState(resolveQbReceiptPresentationTariffAction, { success: false });
  return (
    <form action={action} className="space-y-2 rounded-lg border border-amber-200 bg-amber-50 p-3 text-sm">
      <input type="hidden" name="receipt_id" value={receiptId} />
      <input type="hidden" name="line_id" value={line.id} />
      <p className="font-medium">{line.productName} · Falta la tarifa de {line.commercialTariffUnitSnapshot}</p>
      <div className="grid gap-2 sm:grid-cols-2">
        <label className="grid gap-1">Tarifa aprobada (Bs)
          <input name="amount" type="number" min="0.0001" max="9999999999.9999" step="0.0001" required className="rounded border bg-white p-2" />
        </label>
        <label className="grid gap-1">Motivo
          <input name="reason" required minLength={3} maxLength={500} className="rounded border bg-white p-2" />
        </label>
      </div>
      <button disabled={pending} className="rounded border bg-white px-3 py-2 font-medium">
        {pending ? "Guardando…" : "Aprobar para este pedido"}
      </button>
      {state.message && <p role="status">{state.message}</p>}
    </form>
  );
}

type ReceiptLineWorkspaceProps = {
  receipt: QbReceipt;
  relatedReceipts: QbReceipt[];
  comparisonUnits?: QbReceiptComparisonUnit[];
  emitAction: (formData: FormData) => void;
  emitPending: boolean;
  voidAction: (formData: FormData) => void;
  voidPending: boolean;
  hideMonthlySummary?: boolean;
};

export function ReceiptLineWorkspace(props: ReceiptLineWorkspaceProps) {
  const savedPricing = JSON.stringify(props.receipt.lines.map((line) => [
    line.id, line.costBaseUnitSnapshot, line.costSource, line.receiptCostSaved, line.saleTotalPrecise,
    line.distanceFactorPercent, line.exigencyFactorPercent, line.weatherFactorPercent,
    line.extraordinaryFactorPercent, line.notes,
  ]));
  return <AdminReceiptLineWorkspace key={savedPricing} {...props} />;
}

function AdminReceiptLineWorkspace({
  receipt,
  comparisonUnits = [],
  emitAction,
  emitPending,
  voidAction,
  voidPending,
}: ReceiptLineWorkspaceProps) {
  const [state, action, pending] = useActionState(setQbReceiptLinePricingAction, { success: false });
  const [refreshState, refreshAction, refreshPending] = useActionState(refreshQbDraftReceiptCostsAction, { success: false });
  const editable = receipt.status === "borrador";
  const [drafts, setDrafts] = useState<Record<string, Draft>>({});
  const [displayUnitByLine, setDisplayUnitByLine] = useState<Record<string, string>>({});
  const [calculationsOpen, setCalculationsOpen] = useState(false);
  const [overridingFifoLine, setOverridingFifoLine] = useState<QbReceiptLine | null>(null);
  const [viewOrder, setViewOrder] = useState("all");
  const [activeCell, setActiveCell] = useState<GridCellCoords | null>(null);
  const scrollContainerId = `qb-receipt-grid-scroll-${receipt.id}`;

  const weightUnits = useMemo(() => toWeightUnits(comparisonUnits), [comparisonUnits]);
  const optionsByLine = useMemo(() => {
    const map = new Map<string, ReceiptCostUnitOption[]>();
    for (const line of receipt.lines) {
      map.set(line.id, getReceiptCostUnitOptions(line, weightUnits));
    }
    return map;
  }, [receipt.lines, weightUnits]);

  const hasUnsavedChanges = receipt.lines.some((line) => {
    const current = drafts[line.id] ?? initialDraft(line, editable);
    const initial = initialDraft(line, editable);
    return (
      current.cost !== initial.cost ||
      current.distance !== initial.distance ||
      current.exigency !== initial.exigency ||
      current.weather !== initial.weather ||
      current.extraordinary !== initial.extraordinary ||
      current.notes !== initial.notes
    );
  });

  const lines = receipt.lines.filter((line) => viewOrder === "all" || line.orderId === viewOrder);
  const hasPendingLines = receipt.lines.some((line) => line.costSource === null || line.costBaseUnitSnapshot === null);

  // Ordered visible rows list for 2D keyboard navigation
  const visibleRows = useMemo(() => {
    const ordered: QbReceiptLine[] = [];
    for (const order of receipt.orders.filter((o) => viewOrder === "all" || o.orderId === viewOrder)) {
      const orderLines = lines.filter((l) => l.orderId === order.orderId);
      const categories = [...new Set(orderLines.map((l) => l.categoryName ?? "Sin categoría"))];
      for (const category of categories) {
        for (const l of orderLines.filter((x) => (x.categoryName ?? "Sin categoría") === category)) {
          ordered.push(l);
        }
      }
    }
    return ordered;
  }, [receipt.orders, lines, viewOrder]);

  const rowIndexByLineId = useMemo(
    () => new Map(visibleRows.map((line, index) => [line.id, index])),
    [visibleRows],
  );

  const payload = JSON.stringify(
    receipt.lines
      .filter((line) => {
        const draft = drafts[line.id] ?? initialDraft(line, editable);
        return !isUnconfirmedDefaultReceiptCost({
          cost: draft.cost,
          costTouched: Boolean(draft.costTouched),
          costBaseUnitSnapshot: line.costBaseUnitSnapshot,
          suggestedCostBaseUnit: line.suggestedCostBaseUnit,
        });
      })
      .map((line) => {
        const draft = drafts[line.id] ?? initialDraft(line, editable);
        const options = optionsByLine.get(line.id) ?? [];
        const chosenUnit = options.find((opt) => opt.id === draft.costUnitId);
        let metadata: Record<string, string | number | null> = {};
        if (draft.costTouched && chosenUnit && chosenUnit.kind === "weight" && draft.cost.trim() !== "") {
          const baseOpt = options[0];
          const displayRate = convertReceiptCostRate({ rate: draft.cost, fromUnit: baseOpt, toUnit: chosenUnit });
          if (displayRate !== null) {
            const converted = costBaseUnitFromEnteredRate({ enteredRate: displayRate, selectedUnit: chosenUnit, line });
            if (converted) {
              metadata = {
                costTotalInput: converted.costTotalInput,
                costBasis: converted.costBasis,
                costRate: converted.costRate,
                costReferenceUnitId: converted.costReferenceUnitId,
                costReferenceUnitSymbol: converted.costReferenceUnitSymbol,
                costReferenceFactorToKg: converted.costReferenceFactorToKg,
                costQuantity: converted.costQuantity,
              };
            }
          }
        }
        return {
          lineId: line.id,
          costBaseUnit: draft.cost,
          distanceFactorPercent: draft.distance,
          exigencyFactorPercent: draft.exigency,
          weatherFactorPercent: draft.weather,
          extraordinaryFactorPercent: draft.extraordinary,
          notes: draft.notes,
          ...metadata,
        };
      }),
  );

  const previews = useMemo(
    () => receipt.lines.map((line) => linePreview(line, drafts[line.id] ?? initialDraft(line, editable), !editable)),
    [drafts, editable, receipt.lines],
  );
  const complete = previews.every(Boolean) && previews.length > 0;
  const totals = complete
    ? sumReceiptAmounts(previews.map((item) => ({ costTotal: item!.costTotal, saleTotal: item!.saleTotal })))
    : null;

  function change(lineId: string, field: Exclude<keyof Draft, "costTouched" | "costUnitId">, value: string) {
    setDrafts((current) => {
      const line = receipt.lines.find((l) => l.id === lineId)!;
      const base = current[lineId] ?? initialDraft(line, editable);
      return {
        ...current,
        [lineId]: {
          ...base,
          [field]: value,
          ...(field === "cost" ? { costTouched: true } : {}),
        },
      };
    });
  }

  function changeCostInSelectedUnit(line: QbReceiptLine, enteredValue: string, selectedUnit: ReceiptCostUnitOption, baseUnit: ReceiptCostUnitOption) {
    if (enteredValue.trim() === "") {
      change(line.id, "cost", "");
      return;
    }
    const baseRate = convertReceiptCostRate({
      rate: enteredValue,
      fromUnit: selectedUnit,
      toUnit: baseUnit,
    });
    if (baseRate === null) return;
    setDrafts((current) => {
      const base = current[line.id] ?? initialDraft(line, editable);
      return {
        ...current,
        [line.id]: {
          ...base,
          cost: baseRate,
          costTouched: true,
          costUnitId: selectedUnit.id,
        },
      };
    });
  }

  function focusCell(coords: GridCellCoords) {
    setActiveCell(coords);
    const cell = document.getElementById(gridCellId(coords.row, coords.col));
    if (!cell) return;
    const container = document.getElementById(scrollContainerId);
    if (container) {
      const cRect = container.getBoundingClientRect();
      const cellRect = cell.getBoundingClientRect();
      const pinnedLeftOffset = window.innerWidth >= 1024 ? 624 : window.innerWidth >= 768 ? 222 : 180;
      const headerHeight = 40;
      if (cellRect.left < cRect.left + pinnedLeftOffset && coords.col >= 6) {
        container.scrollLeft -= (cRect.left + pinnedLeftOffset) - cellRect.left + 8;
      } else if (cellRect.right > cRect.right) {
        container.scrollLeft += cellRect.right - cRect.right + 8;
      }
      if (cellRect.top < cRect.top + headerHeight) {
        container.scrollTop -= (cRect.top + headerHeight) - cellRect.top + 4;
      } else if (cellRect.bottom > cRect.bottom) {
        container.scrollTop += cellRect.bottom - cRect.bottom + 4;
      }
    }
    const focusable = cell.querySelector<HTMLElement>("input:not([disabled]), select:not([disabled]), button:not([disabled])");
    if (focusable) focusable.focus({ preventScroll: true });
    else cell.focus({ preventScroll: true });
  }

  function handleGridKeyDown(event: React.KeyboardEvent, rowIdx: number, colIdx: number) {
    const target = event.target as HTMLElement;
    const isInput = target.tagName === "INPUT";
    const isEditableInput = isInput && (target as HTMLInputElement).type !== "checkbox" && (target as HTMLInputElement).type !== "radio";

    if (event.key === "Escape" && isEditableInput) {
      const cell = document.getElementById(gridCellId(rowIdx, colIdx));
      cell?.focus({ preventScroll: true });
      return;
    }

    const next = resolveReceiptGridNavigation(
      { row: rowIdx, col: colIdx },
      visibleRows.length,
      COL_COUNT,
      {
        key: event.key,
        shiftKey: event.shiftKey,
        altKey: event.altKey,
        ctrlKey: event.ctrlKey,
        metaKey: event.metaKey,
        targetTagName: target.tagName,
        targetInputType: isInput ? (target as HTMLInputElement).type : undefined,
        selectionStart: isEditableInput && (target as HTMLInputElement).type !== "number" ? (target as HTMLInputElement).selectionStart : null,
        selectionEnd: isEditableInput && (target as HTMLInputElement).type !== "number" ? (target as HTMLInputElement).selectionEnd : null,
        valueLength: isEditableInput ? (target as HTMLInputElement).value.length : 0,
        isEditing: isEditableInput && document.activeElement === target,
      },
    );
    if (!next) return;
    event.preventDefault();
    focusCell(next);
  }

  return (
    <div className="min-w-0 space-y-3">
      <div className="flex flex-wrap items-end justify-between gap-2">
        <div>
          <h3 className="font-semibold">{receipt.customerName} · {receipt.number}</h3>
          <p className="text-xs text-muted-foreground">
            Cantidad real entregada y precio por producto · Navega con flechas ↑↓←→, Tab o Enter
          </p>
        </div>
        <div className="flex flex-wrap items-center gap-2">
          {editable && hasPendingLines ? (
            <form action={refreshAction}>
              <input type="hidden" name="receipt_id" value={receipt.id} />
              <button
                type="submit"
                disabled={refreshPending || hasUnsavedChanges}
                title="Busca consumos FIFO o compras confirmadas del mismo día para las líneas pendientes"
                className="inline-flex h-8 items-center gap-1.5 rounded border border-sky-300 bg-sky-50 px-2.5 text-xs font-medium text-sky-900 hover:bg-sky-100 disabled:opacity-50"
              >
                <RefreshCw className={`size-3.5 ${refreshPending ? "animate-spin" : ""}`} />
                {refreshPending ? "Actualizando…" : "Actualizar costos del día"}
              </button>
            </form>
          ) : null}
          <button
            type="button"
            className="h-8 rounded border border-emerald-300 bg-emerald-50 px-2.5 text-xs font-medium text-emerald-900 hover:bg-emerald-100 disabled:opacity-50"
            disabled={!receipt.lines.length}
            onClick={() => setCalculationsOpen(true)}
          >
            Ver cálculos
          </button>
          <label className="text-xs">
            Pedido
            <select
              className="ml-2 h-8 rounded border bg-white px-2"
              value={viewOrder}
              onChange={(event) => setViewOrder(event.target.value)}
            >
              <option value="all">Todos los pedidos</option>
              {receipt.orders.map((order) => (
                <option key={order.orderId} value={order.orderId}>{order.orderReference}</option>
              ))}
            </select>
          </label>
        </div>
      </div>

      {state.message && <p role="status" className={`rounded border px-2.5 py-1.5 text-sm ${state.success ? "border-emerald-200 bg-emerald-50 text-emerald-900" : "border-rose-200 bg-rose-50 text-rose-900"}`}>{state.message}</p>}
      {refreshState.message && <p role="status" className={`rounded border px-2.5 py-1.5 text-sm ${refreshState.success ? "border-sky-200 bg-sky-50 text-sky-900" : "border-rose-200 bg-rose-50 text-rose-900"}`}>{refreshState.message}</p>}
      {editable && lines.filter((line) => line.commercialTariffUnitSnapshot && line.basePriceUsed === null)
        .map((line) => <PendingPresentationTariff key={line.id} receiptId={receipt.id} line={line} />)}

      <form action={action} className="space-y-3">
        <input type="hidden" name="receipt_id" value={receipt.id} />
        <input type="hidden" name="lines" value={payload} />
        <div
          id={scrollContainerId}
          className="relative max-h-[72vh] w-full overflow-auto rounded-lg border border-slate-200 bg-white"
        >
          <table className="w-full min-w-[1780px] border-separate border-spacing-0 text-sm">
            <thead>
              <tr>
                {COLUMNS.map((col, colIndex) => (
                  <th key={col.key} className={`${stickyHeaderClass(colIndex)} ${col.width} text-left`}>
                    {col.label}
                  </th>
                ))}
              </tr>
            </thead>
            <tbody>
              {receipt.orders
                .filter((order) => viewOrder === "all" || order.orderId === viewOrder)
                .map((order) => {
                  const orderLines = lines.filter((line) => line.orderId === order.orderId);
                  const categories = [...new Set(orderLines.map((line) => line.categoryName ?? "Sin categoría"))];
                  return categories.map((category) => (
                    <Fragment key={`${order.orderId}:${category}`}>
                      <tr className="bg-slate-50">
                        <td colSpan={COL_COUNT} className="border-b border-slate-200 bg-slate-50 px-2 py-1.5 font-semibold text-slate-800">
                          <span className="sticky left-2 inline-block">{order.orderReference} · {category}</span>
                        </td>
                      </tr>
                      {orderLines
                        .filter((line) => (line.categoryName ?? "Sin categoría") === category)
                        .map((line, index) => {
                          const rowIdx = rowIndexByLineId.get(line.id) ?? 0;
                          const draft = drafts[line.id] ?? initialDraft(line, editable);
                          const preview = linePreview(line, draft, !editable);
                          const unitSale = preview?.unitSale ?? (!editable ? line.finalUnitPrice : null);
                          const { costPerArroba, salePerArroba: arrobaDisplay } = receiptReferenceAmounts(line, preview);
                          const options = optionsByLine.get(line.id) ?? [{
                            id: `base:${line.baseUnitSymbol}`,
                            label: `Bs/${line.baseUnitSymbol}`,
                            symbol: line.baseUnitSymbol,
                            kind: "base" as const,
                            kilograms: line.baseUnitKgFactor ?? null,
                            conversionFactorToBase: 1,
                          }];
                          const baseOpt = options[0];
                          const selectedUnitId = displayUnitByLine[line.id] ?? resolveDefaultDisplayUnitId(line, options);
                          const selectedUnit = options.find((opt) => opt.id === selectedUnitId) ?? baseOpt;
                          const displayCostValue = draft.cost.trim() === ""
                            ? ""
                            : (convertReceiptCostRate({ rate: draft.cost, fromUnit: baseOpt, toUnit: selectedUnit }) ?? draft.cost);
                          const isCostReadOnly = !editable || line.costSource === "fifo";
                          const cellProps = (colIdx: number, extra = "") => {
                            const focused = activeCell?.row === rowIdx && activeCell?.col === colIdx;
                            return {
                              id: gridCellId(rowIdx, colIdx),
                              tabIndex: focused ? 0 : -1,
                              onFocus: () => setActiveCell({ row: rowIdx, col: colIdx }),
                              onClick: () => setActiveCell({ row: rowIdx, col: colIdx }),
                              onKeyDown: (event: React.KeyboardEvent) => handleGridKeyDown(event, rowIdx, colIdx),
                              className: `${stickyCellClass(colIdx)} ${extra} outline-none ${focused ? "ring-2 ring-inset ring-emerald-600" : ""}`,
                            };
                          };
                          const factorInput = (field: "distance" | "exigency" | "weather" | "extraordinary") => (
                            <input
                              aria-label={`${field} ${line.productName}`}
                              type="number"
                              min={0}
                              step="any"
                              disabled={!editable || line.inputMode === "amount_bs"}
                              className="h-8 w-16 rounded border bg-white px-1.5 text-right text-xs disabled:bg-slate-100"
                              value={draft[field]}
                              onChange={(event) => change(line.id, field, event.target.value)}
                            />
                          );
                          const hasEquivalenceForArroba = line.costArrobaFactor !== null || Boolean(line.commercialArrobaQuantity);
                          return (
                            <tr key={line.id} className="align-middle hover:bg-slate-50/40">
                              <td {...cellProps(0, `${COLUMNS[0].width} px-2 py-1.5 text-center tabular-nums`)}>{index + 1}</td>
                              <td {...cellProps(1, `${COLUMNS[1].width} truncate px-2 py-1.5 text-xs text-slate-600`)}>{line.productCode ?? "—"}</td>
                              <td {...cellProps(2, `${COLUMNS[2].width} px-2 py-1.5 font-medium leading-tight`)}>{line.productName}</td>
                              <td {...cellProps(3, `${COLUMNS[3].width} px-2 py-1.5 text-xs`)}>{line.baseUnitSymbol}</td>
                              <td {...cellProps(4, `${COLUMNS[4].width} whitespace-nowrap px-2 py-1.5 text-right text-xs`)}>{commercialQuantity(line)}</td>
                              <td {...cellProps(5, `${COLUMNS[5].width} px-2 py-1.5 text-xs`)}>
                                <span className="whitespace-nowrap">{actualWeight(line)}</span>
                                {line.actualWeightKilograms == null && line.deliveredWeightKilograms != null ? (
                                  <span className="block text-[11px] leading-tight text-slate-500">
                                    Eq.: {qty(line.deliveredWeightKilograms)} KG
                                  </span>
                                ) : null}
                              </td>
                              <td {...cellProps(6, "px-1 py-1")}>{factorInput("distance")}</td>
                              <td {...cellProps(7, "px-1 py-1")}>{factorInput("exigency")}</td>
                              <td {...cellProps(8, "px-1 py-1")}>{factorInput("weather")}</td>
                              <td {...cellProps(9, "px-1 py-1")}>{factorInput("extraordinary")}</td>
                              <td {...cellProps(10, "px-2 py-1.5 text-right tabular-nums text-xs")}>
                                {preview ? `${preview.factorTotalPct}%` : "—"}
                              </td>
                              <td {...cellProps(11, "px-2 py-1.5")}>
                                <div className="flex items-center gap-1 whitespace-nowrap">
                                  <input
                                    aria-label={`cost ${line.productName}`}
                                    type="number"
                                    min={0}
                                    step="any"
                                    disabled={isCostReadOnly}
                                    className="h-8 w-24 rounded border bg-white px-1.5 text-right text-xs tabular-nums disabled:bg-slate-100"
                                    value={formatDisplayCostRate(displayCostValue)}
                                    onChange={(event) => changeCostInSelectedUnit(line, event.target.value, selectedUnit, baseOpt)}
                                  />
                                  <select
                                    aria-label={`Unidad de tarifa de costo ${line.productName}`}
                                    value={selectedUnit.id}
                                    onChange={(event) => {
                                      // Display conversion ONLY: does not alter economic cost total,
                                      // does not mark the line dirty, and never mutates FIFO or tariffs.
                                      setDisplayUnitByLine((current) => ({ ...current, [line.id]: event.target.value }));
                                    }}
                                    className="h-8 rounded border bg-slate-50 px-1 text-xs font-medium text-slate-800"
                                    title="Cambiar unidad de visualización de la tarifa sin alterar el costo total"
                                  >
                                    {options.map((opt) => (
                                      <option key={opt.id} value={opt.id}>{opt.label}</option>
                                    ))}
                                  </select>
                                </div>
                                {selectedUnit.id !== baseOpt.id && draft.cost.trim() !== "" && Number(draft.cost) > 0 ? (
                                  <span className="block text-[11px] text-sky-800">
                                    Base real: Bs {money(draft.cost)}/{baseOpt.symbol}
                                  </span>
                                ) : null}
                                {editable && (needsLegacyCostReview(line) || line.costSource === "purchase_snapshot") ? (
                                  <span className="block text-[11px] text-amber-800">Referencia de compra excluida</span>
                                ) : null}
                                {line.costSource === "fifo" && (!draft.costTouched || draft.cost === formatDraftCost(line.costBaseUnitSnapshot)) ? (
                                  <>
                                    <span className="block text-[11px] font-medium text-emerald-800">
                                      Costo FIFO ({line.fifoLotCount === 1 ? "1 lote" : `${line.fifoLotCount ?? 0} lotes`})
                                    </span>
                                    {line.fifoLotsSummary ? (
                                      <span className="block max-w-56 whitespace-normal text-[11px] text-slate-600">{line.fifoLotsSummary}</span>
                                    ) : null}
                                    {editable ? (
                                      <button
                                        type="button"
                                        onClick={() => setOverridingFifoLine(line)}
                                        className="mt-0.5 inline-block text-[11px] font-medium text-amber-800 underline hover:text-amber-900"
                                      >
                                        Corregir costo FIFO...
                                      </button>
                                    ) : null}
                                  </>
                                ) : null}
                                {line.costSource === "purchase_reference" && (!draft.costTouched || draft.cost === formatDraftCost(line.costBaseUnitSnapshot)) ? (
                                  <span className="block text-[11px] font-medium text-sky-800">
                                    Ref. compra del mismo día
                                    {line.costRateSnapshot && line.costReferenceUnitSymbolSnapshot
                                      ? ` (${money(line.costRateSnapshot)} Bs/${line.costReferenceUnitSymbolSnapshot})`
                                      : ""}
                                  </span>
                                ) : null}
                                {editable && line.costBaseUnitSnapshot === null && !draft.costTouched ? (
                                  (line.fifoUnknownQuantity ?? 0) > 0 ? (
                                    <>
                                      <span className="block max-w-56 whitespace-normal text-[11px] text-amber-800">
                                        Costo pendiente: consumo sin costo conocido ({qty(line.fifoUnknownQuantity)} {line.baseUnitSymbol})
                                      </span>
                                      {line.fifoLotsSummary ? (
                                        <span className="block max-w-56 whitespace-normal text-[11px] text-slate-600">{line.fifoLotsSummary}</span>
                                      ) : null}
                                    </>
                                  ) : (line.warehouseBaseQuantity ?? 0) > 0 && (line.externalBaseQuantity ?? 0) > 0 ? (
                                    <>
                                      <span className="block max-w-56 whitespace-normal text-[11px] text-amber-800">
                                        Costo pendiente: entrega mixta ({qty(line.warehouseBaseQuantity)} {line.baseUnitSymbol} almacén + {qty(line.externalBaseQuantity)} {line.baseUnitSymbol} externo)
                                      </span>
                                      {line.fifoLotsSummary ? (
                                        <span className="block max-w-56 whitespace-normal text-[11px] text-slate-600">{line.fifoLotsSummary}</span>
                                      ) : null}
                                    </>
                                  ) : line.warehouseBaseQuantity === 0 ? (
                                    <span className="block text-[11px] text-slate-600">Sin stock en almacén · ingresa el costo real</span>
                                  ) : (
                                    <span className="block text-[11px] text-slate-600">Costo pendiente · ingresa el costo real</span>
                                  )
                                ) : null}
                              </td>
                              <td {...cellProps(12, "px-2 py-1.5 text-right font-mono text-xs text-slate-600")}>
                                {costPerArroba !== null
                                  ? `${money(costPerArroba)} Bs/@`
                                  : hasEquivalenceForArroba
                                    ? "Pendiente"
                                    : "Sin equivalencia física"}
                              </td>
                              <td {...cellProps(13, "px-2 py-1.5 text-right font-mono text-[11px] text-slate-600")}>
                                {line.previousSalePrice != null ? (
                                  <>
                                    <div>Última venta: {money(line.previousSalePrice)} Bs/{line.previousSaleUnitSymbol ?? "s/u"}</div>
                                    <span className="block text-[10px]">{line.previousSaleReceiptNumber} · {line.previousSaleIssuedAt?.slice(0, 10)}</span>
                                    {line.previousSaleUnitSymbol !== (line.commercialTariffUnitSnapshot ?? line.baseUnitSymbol) ? (
                                      <span className="block text-[10px] text-amber-800">Unidad distinta</span>
                                    ) : null}
                                  </>
                                ) : "Sin venta anterior emitida"}
                              </td>
                              <td {...cellProps(14, "px-2 py-1.5 text-right font-semibold text-xs tabular-nums")}>
                                {money(unitSale)} {unitSale !== null && line.inputMode !== "amount_bs" ? `Bs/${line.commercialTariffUnitSnapshot ?? line.baseUnitSymbol}` : null}
                              </td>
                              <td {...cellProps(15, "px-2 py-1.5 text-right font-mono text-xs text-slate-600")}>
                                {arrobaDisplay !== null
                                  ? money(arrobaDisplay)
                                  : line.arrobaReferenceIssue ?? "Indica el costo para calcular la venta"}
                                {line.currentSalePricePerArroba !== null && arrobaDisplay !== null && line.currentSalePricePerArroba !== arrobaDisplay ? (
                                  <span className="block font-sans text-[10px] text-slate-500">
                                    Tarifa general: {money(line.currentSalePricePerArroba)} Bs/@
                                  </span>
                                ) : null}
                              </td>
                              <td {...cellProps(16, "px-2 py-1.5 text-right text-xs tabular-nums")}>
                                {money(preview?.costTotal ?? (!editable ? line.costTotalPrecise : null))}
                              </td>
                              <td {...cellProps(17, "px-2 py-1.5 text-right text-xs font-bold text-red-700 tabular-nums")}>
                                {money(preview?.saleTotal ?? (!editable ? line.saleTotalPrecise ?? line.lineTotal : null))}
                              </td>
                              <td {...cellProps(18, "px-2 py-1.5 text-right text-xs tabular-nums")}>
                                {money(preview?.profitTotal ?? (!editable ? line.profitTotalPrecise : null))}
                              </td>
                              <td {...cellProps(19, "px-2 py-1.5 text-right text-xs tabular-nums")}>
                                {money(preview?.unitProfit ?? (!editable ? line.profitUnitPrecise : null))}
                              </td>
                              <td {...cellProps(20, "px-1 py-1")}>
                                <input
                                  aria-label={`notes ${line.productName}`}
                                  type="text"
                                  disabled={!editable}
                                  className="h-8 w-28 rounded border bg-white px-1.5 text-xs disabled:bg-slate-100"
                                  value={draft.notes}
                                  onChange={(event) => change(line.id, "notes", event.target.value)}
                                />
                              </td>
                            </tr>
                          );
                        })}
                    </Fragment>
                  ));
                })}
            </tbody>
          </table>
        </div>
        {receipt.lines.some((line) => line.inputMode === "amount_bs") && (
          <p className="text-xs text-amber-700">Las líneas pedidas por Bs conservan su venta fija; sus factores no se editan.</p>
        )}
        <div className="flex flex-wrap items-center justify-between gap-3 rounded border bg-emerald-50 p-3 text-sm">
          <span>Costo <b>{money(totals?.costTotal ?? null)} Bs</b></span>
          <span className="font-bold text-red-700">
            VENTA TOTAL (Bs): <b>{money(totals?.saleTotal ?? null)}</b>{" "}
            <span className="font-normal">· importe final a cobrar</span>
          </span>
          <span>Utilidad <b>{money(totals?.profitTotal ?? null)} Bs</b></span>
          <span>Margen <b>{totals ? `${money(totals.marginPercent)}%` : "Pendiente"}</b></span>
        </div>
        {editable && (
          <div className="flex flex-wrap gap-2">
            <button disabled={pending} className="rounded bg-emerald-800 px-3 py-2 text-sm text-white disabled:opacity-50">
              {pending ? "Guardando…" : "Guardar factores y costos"}
            </button>
            <Link href={`/recibos/${receipt.id}`} className="rounded border px-3 py-2 text-sm">Vista cliente</Link>
          </div>
        )}
      </form>

      {editable && (
        <div className="flex flex-wrap items-center gap-2">
          <form action={emitAction}>
            <input type="hidden" name="receipt_id" value={receipt.id} />
            <button
              disabled={emitPending || receipt.hasPendingPrices || !complete || hasUnsavedChanges}
              className="rounded bg-slate-900 px-3 py-2 text-sm text-white disabled:opacity-50"
            >
              {emitPending ? "Emitiendo…" : "Emitir recibo"}
            </button>
          </form>
          <form action={voidAction} className="flex gap-2">
            <input type="hidden" name="receipt_id" value={receipt.id} />
            <input name="reason" placeholder="Motivo de anulación" className="h-9 rounded border px-2 text-sm" />
            <button disabled={voidPending} className="rounded border px-3 text-sm">Anular</button>
          </form>
          {hasUnsavedChanges && <span className="text-xs text-amber-700">Guarda los cambios antes de emitir.</span>}
        </div>
      )}

      {calculationsOpen && (
        <CalculationsModal
          lines={receipt.lines}
          drafts={drafts}
          optionsByLine={optionsByLine}
          displayUnitByLine={displayUnitByLine}
          editable={editable}
          issued={!editable}
          onClose={() => setCalculationsOpen(false)}
        />
      )}

      {overridingFifoLine && (
        <OverrideFifoModal
          receiptId={receipt.id}
          line={overridingFifoLine}
          options={optionsByLine.get(overridingFifoLine.id) ?? []}
          onClose={() => setOverridingFifoLine(null)}
        />
      )}
    </div>
  );
}

function OverrideFifoModal({
  receiptId,
  line,
  options,
  onClose,
}: {
  receiptId: string;
  line: QbReceiptLine;
  options: ReceiptCostUnitOption[];
  onClose: () => void;
}) {
  const [state, action, pending] = useActionState(overrideQbReceiptFifoCostAction, { success: false });
  const baseOption = options[0] ?? {
    id: `base:${line.baseUnitSymbol}`,
    label: `Bs/${line.baseUnitSymbol}`,
    symbol: line.baseUnitSymbol,
    kind: "base" as const,
    kilograms: line.baseUnitKgFactor ?? null,
    conversionFactorToBase: 1,
  };
  const [selectedUnitId, setSelectedUnitId] = useState(baseOption.id);
  const [enteredRate, setEnteredRate] = useState("");
  const [reason, setReason] = useState("");
  const selectedUnit = options.find((opt) => opt.id === selectedUnitId) ?? baseOption;
  const convertedBaseCost = enteredRate.trim() !== ""
    ? convertReceiptCostRate({ rate: enteredRate, fromUnit: selectedUnit, toUnit: baseOption })
    : "";
  const effectiveReason = selectedUnit.id !== baseOption.id && enteredRate.trim() !== ""
    ? `${reason.trim()} [Ingresado: Bs ${enteredRate}/${selectedUnit.symbol} → Bs ${convertedBaseCost}/${baseOption.symbol}]`.trim().slice(0, 500)
    : reason;

  return (
    <div role="dialog" aria-modal="true" className="fixed inset-0 z-50 flex items-center justify-center bg-black/50 p-4">
      <div className="w-full max-w-md rounded-lg border bg-white p-5 shadow-xl">
        <h3 className="text-base font-semibold text-slate-900">Corrección excepcional de costo FIFO</h3>
        <p className="mt-1 text-xs text-muted-foreground">
          {line.productName} ({line.productCode ?? "—"}) · Unidad base: {line.baseUnitSymbol}
        </p>

        <div className="mt-3 rounded border border-amber-200 bg-amber-50 p-2.5 text-xs text-amber-900">
          <p className="font-semibold">
            Tarifa actual calculada por FIFO: Bs {money(line.costBaseUnitSnapshot)}/{line.baseUnitSymbol}
          </p>
          {line.fifoLotsSummary && <p className="mt-0.5 text-xs text-slate-700">{line.fifoLotsSummary}</p>}
          <p className="mt-1 text-xs text-amber-800">
            Esta acción anula la tarifa calculada por lotes exclusivamente para este recibo y registra una auditoría con el motivo. No modifica inventario ni consumos FIFO de bodega.
          </p>
        </div>

        {state.message && (
          <p
            role="status"
            className={`mt-2 rounded border px-2 py-1 text-xs ${
              state.success ? "border-emerald-300 bg-emerald-50 text-emerald-800" : "border-red-300 bg-red-50 text-red-800"
            }`}
          >
            {state.message}
          </p>
        )}

        <form action={action} className="mt-3 space-y-3">
          <input type="hidden" name="receipt_id" value={receiptId} />
          <input type="hidden" name="line_id" value={line.id} />
          <input type="hidden" name="new_cost" value={convertedBaseCost || ""} />
          <input type="hidden" name="reason" value={effectiveReason} />

          <div>
            <label className="block text-xs font-medium text-slate-700">
              Nueva tarifa de costo
            </label>
            <div className="mt-1 flex gap-2">
              <input
                type="number"
                step="any"
                min="0.00000001"
                required
                value={enteredRate}
                onChange={(event) => setEnteredRate(event.target.value)}
                placeholder="Ej. 5.00"
                className="h-9 flex-1 rounded border px-2 text-sm"
              />
              <select
                aria-label="Unidad de la nueva tarifa"
                value={selectedUnitId}
                onChange={(event) => setSelectedUnitId(event.target.value)}
                className="h-9 rounded border bg-slate-50 px-2 text-xs font-medium"
              >
                {(options.length ? options : [baseOption]).map((opt) => (
                  <option key={opt.id} value={opt.id}>{opt.label}</option>
                ))}
              </select>
            </div>
            {selectedUnit.id !== baseOption.id && convertedBaseCost ? (
              <p className="mt-1 text-xs text-sky-800">
                Equivalente en unidad base: Bs {money(convertedBaseCost)}/{baseOption.symbol}
              </p>
            ) : null}
          </div>

          <div>
            <label className="block text-xs font-medium text-slate-700">
              Motivo de la corrección (auditoría obligatoria, mín. 3 caracteres)
            </label>
            <textarea
              rows={3}
              minLength={3}
              maxLength={440}
              required
              value={reason}
              onChange={(event) => setReason(event.target.value)}
              placeholder="Indica la razón operativa para corregir la tarifa de este lote..."
              className="mt-1 w-full rounded border p-2 text-xs"
            />
          </div>
          <div className="flex justify-end gap-2 pt-2">
            <button
              type="button"
              onClick={onClose}
              disabled={pending}
              className="rounded border px-3 py-1.5 text-xs font-medium text-slate-700 hover:bg-slate-50"
            >
              Cancelar
            </button>
            <button
              type="submit"
              disabled={pending || !convertedBaseCost || reason.trim().length < 3}
              className="rounded bg-amber-800 px-3 py-1.5 text-xs font-medium text-white hover:bg-amber-900 disabled:opacity-50"
            >
              {pending ? "Guardando..." : "Aplicar corrección con auditoría"}
            </button>
          </div>
        </form>
      </div>
    </div>
  );
}

function CalculationsModal({
  lines,
  drafts,
  optionsByLine,
  displayUnitByLine,
  editable,
  issued,
  onClose,
}: {
  lines: QbReceiptLine[];
  drafts: Record<string, Draft>;
  optionsByLine: Map<string, ReceiptCostUnitOption[]>;
  displayUnitByLine: Record<string, string>;
  editable: boolean;
  issued: boolean;
  onClose: () => void;
}) {
  const [search, setSearch] = useState("");
  const [jumpId, setJumpId] = useState("");
  const [openIds, setOpenIds] = useState<Record<string, boolean>>(() =>
    Object.fromEntries(lines.map((line) => [line.id, true])),
  );
  const [simActive, setSimActive] = useState<Record<string, boolean>>({});
  const [simDrafts, setSimDrafts] = useState<Record<string, Draft>>({});

  const normalizedSearch = search.trim().normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase();
  const visibleLines = useMemo(
    () =>
      lines.filter((line) => {
        if (!normalizedSearch) return true;
        const text = `${line.productName} ${line.productCode ?? ""} ${line.orderReference}`.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase();
        return text.includes(normalizedSearch);
      }),
    [lines, normalizedSearch],
  );

  function toggleAll(open: boolean) {
    setOpenIds(Object.fromEntries(lines.map((line) => [line.id, open])));
  }

  function jumpToProduct(lineId: string) {
    setJumpId(lineId);
    if (!lineId) return;
    setOpenIds((current) => ({ ...current, [lineId]: true }));
    requestAnimationFrame(() => {
      document.getElementById(`calc-section-${lineId}`)?.scrollIntoView({ behavior: "smooth", block: "start" });
    });
  }

  return (
    <Dialog open onOpenChange={(open) => { if (!open) onClose(); }}>
      <DialogContent className="max-h-[92dvh] overflow-y-auto sm:max-w-4xl">
        <DialogTitle>Ver cálculos ({lines.length} productos)</DialogTitle>
        <DialogDescription>
          {issued ? "Valores históricos del recibo emitido." : "Vista previa del borrador."} Todos los productos del recibo aparecen aquí; la simulación no guarda cambios.
        </DialogDescription>

        <div className="flex flex-wrap items-center gap-2 rounded-lg border bg-slate-50 p-2.5">
          <div className="relative min-w-[200px] flex-1">
            <Search className="pointer-events-none absolute left-2.5 top-2.5 size-3.5 text-slate-400" />
            <input
              type="search"
              aria-label="Buscar producto en cálculos"
              placeholder="Buscar producto…"
              value={search}
              onChange={(event) => setSearch(event.target.value)}
              className="h-8 w-full rounded border bg-white pl-8 pr-2 text-xs"
            />
          </div>
          <select
            aria-label="Ir rápido a producto"
            value={jumpId}
            onChange={(event) => jumpToProduct(event.target.value)}
            className="h-8 max-w-60 rounded border bg-white px-2 text-xs"
          >
            <option value="">Ir rápido a…</option>
            {lines.map((item) => (
              <option key={item.id} value={item.id}>{item.productName} · {item.orderReference}</option>
            ))}
          </select>
          <button type="button" onClick={() => toggleAll(true)} className="h-8 rounded border bg-white px-2 text-xs hover:bg-slate-100">
            Expandir todos
          </button>
          <button type="button" onClick={() => toggleAll(false)} className="h-8 rounded border bg-white px-2 text-xs hover:bg-slate-100">
            Contraer todos
          </button>
        </div>

        <div className="space-y-3">
          {visibleLines.map((line, index) => {
            const baseDraft = drafts[line.id] ?? initialDraft(line, editable);
            const isSimulating = Boolean(simActive[line.id]);
            const localDraft = simDrafts[line.id] ?? baseDraft;
            const activeDraft = isSimulating ? localDraft : baseDraft;
            const result = linePreview(line, activeDraft, issued && !isSimulating);
            const isOpen = Boolean(openIds[line.id]);
            const options = optionsByLine.get(line.id) ?? [];
            const selectedUnitId = displayUnitByLine[line.id] ?? resolveDefaultDisplayUnitId(line, options);
            const selectedUnit = options.find((opt) => opt.id === selectedUnitId) ?? options[0];
            const pendingReasons = [
              !result && line.costBaseUnitSnapshot === null ? "Falta tarifa de costo" : null,
              line.actualWeightKilograms == null && line.deliveredWeightKilograms == null ? "Sin peso físico documentado" : null,
              line.costArrobaFactor === null && !line.commercialArrobaQuantity ? "Sin equivalencia por arroba" : null,
            ].filter((r): r is string => Boolean(r));

            return (
              <section
                id={`calc-section-${line.id}`}
                key={line.id}
                className="overflow-hidden rounded-lg border border-slate-200 bg-white"
              >
                <button
                  type="button"
                  onClick={() => setOpenIds((current) => ({ ...current, [line.id]: !isOpen }))}
                  className="flex w-full items-center justify-between gap-2 bg-slate-50 px-3 py-2.5 text-left hover:bg-slate-100"
                >
                  <div className="flex min-w-0 items-center gap-2">
                    {isOpen ? <ChevronDown className="size-4 shrink-0 text-slate-600" /> : <ChevronRight className="size-4 shrink-0 text-slate-600" />}
                    <span className="font-semibold text-sm text-slate-900">
                      {index + 1}. {line.productName}
                    </span>
                    <span className="text-xs text-slate-500">
                      {line.orderReference} · {commercialQuantity(line)}
                    </span>
                  </div>
                  <div className="flex shrink-0 items-center gap-2 text-xs">
                    {result ? (
                      <span className="rounded-full bg-emerald-100 px-2 py-0.5 font-medium text-emerald-900">
                        Venta: Bs {money(result.saleTotal)}
                      </span>
                    ) : (
                      <span className="rounded-full bg-amber-100 px-2 py-0.5 font-medium text-amber-900">
                        Dato pendiente
                      </span>
                    )}
                  </div>
                </button>

                {isOpen ? (
                  <div className="space-y-3 border-t p-3 text-sm">
                    <div className="flex flex-wrap items-center gap-x-4 gap-y-1 text-xs text-slate-700">
                      <span><b>Origen del costo:</b> {costSourceLabel(line)}</span>
                      {line.fifoLotsSummary ? <span>{line.fifoLotsSummary}</span> : null}
                      <span><b>Entrega física:</b> {qty(line.deliveredBaseQuantity)} {line.baseUnitSymbol}</span>
                      <span><b>Comercial:</b> {commercialQuantity(line)}</span>
                      <span>
                        <b>Peso:</b>{" "}
                        {line.actualWeightKilograms != null
                          ? `${qty(line.actualWeightKilograms)} KG (medido)`
                          : line.deliveredWeightKilograms != null
                            ? `${qty(line.deliveredWeightKilograms)} KG (equivalente)`
                            : "No disponible"}
                      </span>
                    </div>

                    {pendingReasons.length ? (
                      <p className="rounded border border-amber-200 bg-amber-50 px-2.5 py-1.5 text-xs text-amber-900">
                        Pendiente en este producto: {pendingReasons.join(" · ")}.
                      </p>
                    ) : null}

                    <label className="inline-flex cursor-pointer items-center gap-2 text-xs font-medium">
                      <input
                        type="checkbox"
                        checked={isSimulating}
                        onChange={(event) => {
                          const checked = event.target.checked;
                          setSimActive((current) => ({ ...current, [line.id]: checked }));
                          if (checked && !simDrafts[line.id]) {
                            setSimDrafts((current) => ({ ...current, [line.id]: { ...baseDraft } }));
                          }
                        }}
                      />
                      Simular sin guardar
                    </label>

                    {isSimulating ? (
                      <div className="grid grid-cols-2 gap-2 rounded border border-amber-200 bg-amber-50 p-2.5 text-xs sm:grid-cols-5">
                        {([
                          ["cost", `Costo Bs/${line.baseUnitSymbol}`],
                          ["distance", "Distancia %"],
                          ["exigency", "Exigencia %"],
                          ["weather", "Clima %"],
                          ["extraordinary", "Extraord. %"],
                        ] as const).map(([field, label]) => (
                          <label key={field}>
                            {label}
                            <input
                              type="number"
                              min="0"
                              step="any"
                              value={localDraft[field]}
                              className="mt-1 w-full rounded border bg-white p-1.5 text-xs"
                              onChange={(event) =>
                                setSimDrafts((current) => ({
                                  ...current,
                                  [line.id]: { ...localDraft, [field]: event.target.value, costTouched: true },
                                }))
                              }
                            />
                          </label>
                        ))}
                        <p className="col-span-full text-[11px] text-amber-900">
                          Simulación temporal: no cambia costos FIFO, tarifas ni este recibo.
                        </p>
                      </div>
                    ) : null}

                    {result ? (
                      <CalculationBreakdown
                        line={line}
                        result={result}
                        factors={activeDraft}
                        displayOption={selectedUnit}
                        baseOption={options[0]}
                      />
                    ) : (
                      <p className="rounded border border-dashed p-3 text-xs text-slate-600">
                        Completa la tarifa de costo pendiente (o activa «Simular sin guardar») para calcular importes, venta y utilidad de {line.productName}.
                      </p>
                    )}
                  </div>
                ) : null}
              </section>
            );
          })}
          {!visibleLines.length ? (
            <p className="py-6 text-center text-sm text-muted-foreground">No hay productos que coincidan con la búsqueda.</p>
          ) : null}
        </div>
      </DialogContent>
    </Dialog>
  );
}

function CalculationBreakdown({
  line,
  result,
  factors,
  displayOption,
  baseOption,
}: {
  line: QbReceiptLine;
  result: NonNullable<ReturnType<typeof linePreview>>;
  factors: Draft;
  displayOption?: ReceiptCostUnitOption;
  baseOption?: ReceiptCostUnitOption;
}) {
  const q = line.deliveredBaseQuantity;
  const unit = line.baseUnitSymbol;
  const reference = receiptReferenceAmounts(line, result);
  const convertedRate =
    displayOption && baseOption && displayOption.id !== baseOption.id
      ? convertReceiptCostRate({ rate: result.costBaseUnit, fromUnit: baseOption, toUnit: displayOption })
      : null;

  const entry = (title: string, purpose: string, formula: string, values: string) => (
    <section className="rounded border bg-slate-50 p-2.5 text-xs">
      <h4 className="font-semibold text-slate-900">{title}</h4>
      <p className="text-[11px] text-slate-600">{purpose}</p>
      <p className="mt-1 text-[11px] text-slate-700">{formula}</p>
      <p className="mt-0.5 font-medium tabular-nums text-slate-950">{values}</p>
    </section>
  );

  return (
    <div className="grid gap-2 sm:grid-cols-2">
      {entry(
        "Tarifa de costo unitario",
        "Costo aplicado a la cantidad física entregada; conserva su origen FIFO, referencia o manual.",
        "Costo total ÷ cantidad física",
        `${money(result.costTotal)} ÷ ${qty(q)} = ${money(result.costBaseUnit)} Bs/${unit}${convertedRate ? ` (≡ ${money(convertedRate)} Bs/${displayOption!.symbol})` : ""}`,
      )}
      {entry(
        "Costo referencial por arroba",
        "Equivalente informativo de esta entrega, sin modificar FIFO.",
        line.commercialArrobaQuantity ? "Costo total ÷ ARROBAS entregadas" : "Costo total ÷ cantidad física × factor por arroba",
        reference.costPerArroba === null
          ? "Sin equivalencia física verificable"
          : line.commercialArrobaQuantity
            ? `${money(result.costTotal)} ÷ ${qty(line.commercialArrobaQuantity)} ARROBA = ${money(reference.costPerArroba)} Bs/@`
            : `${money(result.costTotal)} ÷ ${qty(q)} × ${qty(line.costArrobaFactor)} = ${money(reference.costPerArroba)} Bs/@`,
      )}
      {entry(
        "Precio referencial por arroba",
        "Equivalente de la venta de esta misma cantidad entregada.",
        line.commercialArrobaQuantity ? "Venta total ÷ ARROBAS entregadas" : "Venta total ÷ cantidad física × factor por arroba",
        reference.salePerArroba === null
          ? "Sin equivalencia física verificable"
          : line.commercialArrobaQuantity
            ? `${money(result.saleTotal)} ÷ ${qty(line.commercialArrobaQuantity)} ARROBA = ${money(reference.salePerArroba)} Bs/@`
            : `${money(result.saleTotal)} ÷ ${qty(q)} × ${qty(line.arrobaFactor)} = ${money(reference.salePerArroba)} Bs/@`,
      )}
      {entry(
        "Factores y factor total",
        "Distancia, exigencia, clima y extraordinarios aplicados a esta línea.",
        "Distancia + exigencia + clima + extraordinarios",
        `${factors.distance}% + ${factors.exigency}% + ${factors.weather}% + ${factors.extraordinary}% = ${qty(Number(result.factorTotalPct))}%`,
      )}
      {entry(
        "Tarifa de venta",
        "Tarifa comercial aprobada o costo con factores; los pedidos por Bs conservan su importe fijo.",
        line.commercialTariffUnitSnapshot ? "Tarifa aprobada × (1 + factor total / 100)" : "Costo unitario × (1 + factor total / 100)",
        line.inputMode === "amount_bs"
          ? `Venta fija: Bs ${money(result.saleTotal)}`
          : `${money(line.commercialTariffUnitSnapshot ? line.basePriceUsed : result.costBaseUnit)} × (1 + ${qty(Number(result.factorTotalPct))}/100) = ${money(result.unitSale)} Bs/${line.commercialTariffUnitSnapshot ?? unit}`,
      )}
      {entry(
        "Costo total",
        "Costo correspondiente a la cantidad efectivamente entregada.",
        "Cantidad física × costo unitario",
        `${qty(q)} × ${money(result.costBaseUnit)} = Bs ${money(result.costTotal)}`,
      )}
      {entry(
        "Venta total",
        "Importe del recibo; respeta tarifas comerciales y ventas fijas.",
        "Cantidad facturada × tarifa de venta",
        `${qty(line.commercialTariffUnitSnapshot ? line.commercialQuantitySnapshot : q)} × ${money(result.unitSale)} = Bs ${money(result.saleTotal)}`,
      )}
      {entry(
        "Utilidad unitaria y total",
        "Diferencia entre venta y costo para esta línea.",
        "Venta total − costo total | (Venta − costo) ÷ cantidad física",
        `${money(result.saleTotal)} − ${money(result.costTotal)} = Bs ${money(result.profitTotal)} (Bs ${money(result.unitProfit)}/${unit})`,
      )}
    </div>
  );
}
