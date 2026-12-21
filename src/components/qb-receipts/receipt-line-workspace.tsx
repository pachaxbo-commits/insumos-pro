"use client";

import { Fragment, useActionState, useMemo, useState } from "react";
import Link from "next/link";
import Decimal from "decimal.js";
import { Dialog, DialogContent, DialogTitle, DialogDescription } from "@/components/ui/dialog";
import {
  overrideQbReceiptFifoCostAction,
  resolveQbReceiptPresentationTariffAction,
  setQbReceiptLinePricingAction,
} from "@/lib/qb-receipts/actions";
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
import type { QbReceipt, QbReceiptLine } from "@/types/qb-receipts";

type Draft = { cost: string; distance: string; exigency: string; weather: string;
  extraordinary: string; notes: string; costTouched?: boolean };

const money = (value: number | string | null) => value === null ? "—" :
  new Intl.NumberFormat("es-BO", { minimumFractionDigits: 2,
    maximumFractionDigits: 2 }).format(Number(value));
const qty = (value: number | null | undefined) => value == null ? "0" :
  new Intl.NumberFormat("es-BO", { maximumFractionDigits: 4 }).format(value);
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
  return { cost: knownCost ?? (editable ? "0" : ""),
    distance: String(line.distanceFactorPercent), exigency: String(line.exigencyFactorPercent),
    weather: String(line.weatherFactorPercent), extraordinary: String(line.extraordinaryFactorPercent),
    notes: line.notes ?? "" };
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
  if (isUnconfirmedDefaultReceiptCost({cost:draft.cost,costTouched:Boolean(draft.costTouched),costBaseUnitSnapshot:line.costBaseUnitSnapshot,suggestedCostBaseUnit:line.suggestedCostBaseUnit})) return null;
  const costValue = draft.cost;
  if (costValue.trim() === "") return null;
  try {
    const factors = { distance: draft.distance, exigency: draft.exigency,
      weather: draft.weather, extraordinary: draft.extraordinary };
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
      quantity: line.deliveredBaseQuantity, costBaseUnit: costValue, factors, fixedSaleTotal,
    });
    return commercialUnitSale ? { ...preview, unitSale: commercialUnitSale.toString() } : preview;
  } catch { return null; }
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
  receipt: QbReceipt; relatedReceipts: QbReceipt[];
  emitAction: (formData: FormData) => void; emitPending: boolean;
  voidAction: (formData: FormData) => void; voidPending: boolean;
  hideMonthlySummary?: boolean;
};

export function ReceiptLineWorkspace(props: ReceiptLineWorkspaceProps) {
  const savedPricing = JSON.stringify(props.receipt.lines.map((line) => [
    line.id, line.costBaseUnitSnapshot, line.receiptCostSaved, line.saleTotalPrecise,
    line.distanceFactorPercent, line.exigencyFactorPercent, line.weatherFactorPercent,
    line.extraordinaryFactorPercent, line.notes,
  ]));
  return <AdminReceiptLineWorkspace key={savedPricing} {...props} />;
}

function AdminReceiptLineWorkspace({ receipt, relatedReceipts, emitAction, emitPending,
  voidAction, voidPending, hideMonthlySummary = false }: ReceiptLineWorkspaceProps) {
  const [state, action, pending] = useActionState(setQbReceiptLinePricingAction,
    { success: false });
  const editable = receipt.status === "borrador";
  const [drafts, setDrafts] = useState<Record<string, Draft>>({});
  const [calculationLine, setCalculationLine] = useState<QbReceiptLine | null>(null);
  const [overridingFifoLine, setOverridingFifoLine] = useState<QbReceiptLine | null>(null);
  const [month, setMonth] = useState((receipt.periodEnd ?? receipt.createdAt).slice(0, 7));
  const [viewOrder, setViewOrder] = useState("all");

  const hasUnsavedChanges = receipt.lines.some((line) =>
    JSON.stringify(drafts[line.id] ?? initialDraft(line, editable)) !== JSON.stringify(initialDraft(line, editable)));
  const lines = receipt.lines.filter((line) => viewOrder === "all" || line.orderId === viewOrder);
  const payload = JSON.stringify(receipt.lines.filter((line) => {
    const draft = drafts[line.id] ?? initialDraft(line, editable);
    return !isUnconfirmedDefaultReceiptCost({
      cost: draft.cost,
      costTouched: Boolean(draft.costTouched),
      costBaseUnitSnapshot: line.costBaseUnitSnapshot,
      suggestedCostBaseUnit: line.suggestedCostBaseUnit,
    });
  }).map((line) => {
    const draft = drafts[line.id] ?? initialDraft(line, editable);
    return { lineId: line.id, costBaseUnit: draft.cost,
      distanceFactorPercent: draft.distance, exigencyFactorPercent: draft.exigency,
      weatherFactorPercent: draft.weather, extraordinaryFactorPercent: draft.extraordinary,
      notes: draft.notes };
  }));
  const previews = useMemo(() => receipt.lines.map((line) =>
    linePreview(line, drafts[line.id] ?? initialDraft(line, editable), !editable)),
    [drafts, editable, receipt.lines]);
  const complete = previews.every(Boolean) && previews.length > 0;
  const totals = complete ? sumReceiptAmounts(previews.map((item) => ({
    costTotal: item!.costTotal, saleTotal: item!.saleTotal,
  }))) : null;
  const monthly = relatedReceipts.filter((item) => item.status === "emitido"
    && item.customerId === receipt.customerId
    && (item.periodEnd ?? item.issuedAt ?? item.createdAt).slice(0, 7) === month);
  const monthlyKnown = monthly.filter((item) => item.costTotalPrecise !== null
    || (item.lines.length > 0 && item.lines.every((line) => line.purchaseCostTotal !== null)));
  const monthlyAmounts = sumReceiptAmounts(monthlyKnown.map((item) => ({
    costTotal: item.costTotalPrecise ?? item.lines.reduce((sum, line) => sum + (line.purchaseCostTotal ?? 0), 0),
    saleTotal: item.saleTotalPrecise ?? item.totalAmount,
  })));

  function change(lineId: string, field: Exclude<keyof Draft, "costTouched">, value: string) {
    setDrafts((current) => ({ ...current, [lineId]: {
      ...(current[lineId] ?? initialDraft(receipt.lines.find((line) => line.id === lineId)!, editable)),
      [field]: value,
      ...(field === "cost" ? { costTouched: true } : {}),
    } }));
  }

  return <div className={hideMonthlySummary ? "min-w-0" : "grid gap-4 xl:grid-cols-[minmax(0,1fr)_270px]"}>
    <div className="min-w-0 space-y-3">
      <div className="flex flex-wrap items-end justify-between gap-2">
        <div><h3 className="font-semibold">{receipt.customerName} · {receipt.number}</h3>
          <p className="text-xs text-muted-foreground">Cantidad real entregada y precio por producto</p></div>
        <button type="button" className="rounded border px-2 py-1 text-xs text-emerald-800" disabled={!receipt.lines.length} onClick={()=>setCalculationLine(receipt.lines[0]??null)}>Ver cálculos</button>
        <label className="text-xs">Pedido
          <select className="ml-2 h-8 rounded border bg-white px-2" value={viewOrder}
            onChange={(event) => setViewOrder(event.target.value)}>
            <option value="all">Todos los pedidos</option>
            {receipt.orders.map((order) => <option key={order.orderId} value={order.orderId}>
              {order.orderReference}</option>)}
          </select>
        </label>
      </div>
      {state.message && <p role="status" className="rounded border px-2 py-1 text-sm">{state.message}</p>}
      {editable && lines.filter((line) => line.commercialTariffUnitSnapshot && line.basePriceUsed === null)
        .map((line) => <PendingPresentationTariff key={line.id} receiptId={receipt.id} line={line} />)}
      <form action={action} className="space-y-3">
        <input type="hidden" name="receipt_id" value={receipt.id} />
        <input type="hidden" name="lines" value={payload} />
        <div className="overflow-x-auto rounded-lg border">
          <table className="w-full min-w-[1450px] text-sm">
            <thead className="sticky top-0 z-10 bg-slate-100 text-left">
              <tr>{[
                "N°", "Código", "Producto", "UD", "Cantidad comercial", "Peso real", "Dist. %", "Exig. %", "Clima %",
                "Extra. %", "Factor total %", "Tarifa de costo", "Costo ref. / @", "Última venta al cliente", "Tarifa de venta",
                "Precio ref. / @", "Costo total Bs", "Venta total Bs", "Utilidad Bs", "Utilidad Bs/UD", "Observación"
              ].map((name) => (
                <th key={name} className="whitespace-nowrap px-2 py-2 font-semibold">{name}</th>
              ))}</tr>
            </thead>
            <tbody>
              {receipt.orders.filter((order) => viewOrder === "all" || order.orderId === viewOrder)
                .map((order) => {
                  const orderLines = lines.filter((line) => line.orderId === order.orderId);
                  const categories = [...new Set(orderLines.map((line) => line.categoryName ?? "Sin categoría"))];
                  return categories.map((category) => <Fragment key={`${order.orderId}:${category}`}>
                    <tr className="bg-slate-50">
                      <td colSpan={21} className="px-2 py-1.5 font-semibold">
                        {order.orderReference} · {category}</td></tr>
                    {orderLines.filter((line) => (line.categoryName ?? "Sin categoría") === category)
                      .map((line, index) => {
                        const draft = drafts[line.id] ?? initialDraft(line, editable);
                        const preview = linePreview(line, draft, !editable);
                        const unitSale = preview?.unitSale ?? (!editable ? line.finalUnitPrice : null);
                        const {costPerArroba,salePerArroba:arrobaDisplay}=receiptReferenceAmounts(line,preview);
                        const input = (field: Exclude<keyof Draft, "costTouched">, width = "w-16") =>
                          <input aria-label={`${field} ${line.productName}`} type={field === "notes" ? "text" : "number"}
                            min={field === "notes" ? undefined : 0} step={field === "notes" ? undefined : "any"}
                            disabled={!editable || (field === "cost" && line.costSource === "fifo") || (line.inputMode === "amount_bs" &&
                              ["distance","exigency","weather","extraordinary"].includes(field))}
                            className={`${width} h-8 rounded border bg-white px-1.5 text-right disabled:bg-slate-100`}
                            value={draft[field]} onChange={(event) => change(line.id, field, event.target.value)} />;
                        return <tr key={line.id} className="border-t align-middle">
                          <td className="px-2 py-1.5">{index + 1}</td>
                          <td className="px-2 py-1.5">{line.productCode ?? "—"}</td>
                          <td className="max-w-48 px-2 py-1.5 font-medium">{line.productName}</td>
                          <td className="px-2 py-1.5">{line.baseUnitSymbol}</td>
                          <td className="whitespace-nowrap px-2 py-1.5 text-right">{commercialQuantity(line)}</td>
                          <td className="whitespace-nowrap px-2 py-1.5">{actualWeight(line)}{line.actualWeightKilograms == null && line.deliveredWeightKilograms != null ? <span className="block text-xs text-slate-500">Equivalente entregado: {qty(line.deliveredWeightKilograms)} KG · sin nuevo pesaje</span> : null}</td>
                          <td className="px-1 py-1">{input("distance")}</td>
                          <td className="px-1 py-1">{input("exigency")}</td>
                          <td className="px-1 py-1">{input("weather")}</td>
                          <td className="px-1 py-1">{input("extraordinary")}</td>
                          <td className="px-2 py-1.5 text-right">{preview ? `${preview.factorTotalPct}%` : "—"}</td>
                          <td className="px-2 py-1.5 whitespace-nowrap">
                            {input("cost", "w-24")} <span>Bs/{line.baseUnitSymbol}</span>
                            {editable && (needsLegacyCostReview(line) || line.costSource === "purchase_snapshot")
                              ? <span className="block text-amber-800">Referencia de compra excluida</span> : null}
                            {line.costSource === "fifo" && (!draft.costTouched || draft.cost === formatDraftCost(line.costBaseUnitSnapshot))
                              ? <>
                                  <span className="block text-emerald-800">
                                    Costo FIFO ({line.fifoLotCount === 1 ? "1 lote" : `${line.fifoLotCount ?? 0} lotes`})
                                  </span>
                                  {line.fifoLotsSummary
                                    ? <span className="block max-w-56 whitespace-normal text-xs text-slate-600">{line.fifoLotsSummary}</span>
                                    : null}
                                  {editable ? (
                                    <button
                                      type="button"
                                      onClick={() => setOverridingFifoLine(line)}
                                      className="mt-0.5 inline-block text-xs font-medium text-amber-800 underline hover:text-amber-900"
                                    >
                                      Corregir costo FIFO...
                                    </button>
                                  ) : null}
                                </>
                              : null}
                            {editable && line.costBaseUnitSnapshot === null && !draft.costTouched
                              ? (line.fifoUnknownQuantity ?? 0) > 0
                                ? <>
                                    <span className="block max-w-56 whitespace-normal text-amber-800">
                                      Costo pendiente: consumo sin costo conocido ({qty(line.fifoUnknownQuantity)} {line.baseUnitSymbol})
                                    </span>
                                    {line.fifoLotsSummary
                                      ? <span className="block max-w-56 whitespace-normal text-xs text-slate-600">{line.fifoLotsSummary}</span>
                                      : null}
                                  </>
                                : (line.warehouseBaseQuantity ?? 0) > 0 && (line.externalBaseQuantity ?? 0) > 0
                                  ? <>
                                      <span className="block max-w-56 whitespace-normal text-amber-800">
                                        Costo pendiente: entrega mixta ({qty(line.warehouseBaseQuantity)} {line.baseUnitSymbol} almacén + {qty(line.externalBaseQuantity)} {line.baseUnitSymbol} externo)
                                      </span>
                                      {line.fifoLotsSummary
                                        ? <span className="block max-w-56 whitespace-normal text-xs text-slate-600">{line.fifoLotsSummary}</span>
                                        : null}
                                    </>
                                  : line.warehouseBaseQuantity === 0
                                    ? <span className="block text-slate-600">Sin stock en almacén · ingresa el costo real</span>
                                    : <span className="block text-slate-600">Costo pendiente · ingresa el costo real</span>
                              : null}
                          </td>
                          <td className="px-2 py-1.5 text-right font-mono text-slate-600">
                            {costPerArroba !== null ? `${money(costPerArroba)} Bs/@` : "Sin equivalencia física"}
                          </td>
                          <td className="px-2 py-1.5 text-right font-mono text-slate-600">
                            {line.previousSalePrice != null ? <>
                              <div>Última venta a este cliente: {money(line.previousSalePrice)} Bs/{line.previousSaleUnitSymbol ?? "unidad no documentada"}</div>
                              <span className="block text-xs">{line.previousSaleReceiptNumber} · {line.previousSaleIssuedAt?.slice(0,10)}</span>
                              {line.previousSaleUnitSymbol !== (line.commercialTariffUnitSnapshot ?? line.baseUnitSymbol) ? <span className="block text-xs text-amber-800">Unidad distinta de la tarifa actual</span> : null}
                            </> : "Sin venta anterior emitida"}
                          </td>
                          <td className="px-2 py-1.5 text-right font-semibold">{money(unitSale)} {unitSale !== null && line.inputMode !== "amount_bs" ? "Bs/" + (line.commercialTariffUnitSnapshot ?? line.baseUnitSymbol) : null}</td>
                          <td className="px-2 py-1.5 text-right font-mono text-slate-600">
                            {arrobaDisplay !== null ? money(arrobaDisplay) : line.arrobaReferenceIssue ?? "Indica el costo para calcular la venta"}
                            {line.currentSalePricePerArroba !== null && arrobaDisplay !== null &&
                              line.currentSalePricePerArroba !== arrobaDisplay
                              ? <span className="block font-sans text-xs text-slate-500">
                                  Tarifa general configurada: {money(line.currentSalePricePerArroba)} Bs/@
                                </span>
                              : null}
                          </td>
                          <td className="px-2 py-1.5 text-right">{money(preview?.costTotal ?? (!editable ? line.costTotalPrecise : null))}</td>
                          <td className="px-2 py-1.5 text-right font-bold text-red-700">{money(preview?.saleTotal ?? (!editable ? line.saleTotalPrecise ?? line.lineTotal : null))}</td>
                          <td className="px-2 py-1.5 text-right">{money(preview?.profitTotal ?? (!editable ? line.profitTotalPrecise : null))}</td>
                          <td className="px-2 py-1.5 text-right">{money(preview?.unitProfit ?? (!editable ? line.profitUnitPrecise : null))}</td>
                          <td className="px-1 py-1">{input("notes", "w-28")}</td>
                        </tr>;
                      })}
                  </Fragment>);
                })}
            </tbody>
          </table>
        </div>
        {receipt.lines.some((line) => line.inputMode === "amount_bs") &&
          <p className="text-xs text-amber-700">Las líneas pedidas por Bs conservan su venta fija; sus factores no se editan.</p>}
        <div className="flex flex-wrap items-center justify-between gap-3 rounded border bg-emerald-50 p-3 text-sm">
          <span>Costo <b>{money(totals?.costTotal ?? null)} Bs</b></span>
          <span className="font-bold text-red-700">VENTA TOTAL (Bs): <b>{money(totals?.saleTotal ?? null)}</b> <span className="font-normal">· importe final a cobrar</span></span>
          <span>Utilidad <b>{money(totals?.profitTotal ?? null)} Bs</b></span>
          <span>Margen <b>{totals ? `${money(totals.marginPercent)}%` : "Pendiente"}</b></span>
        </div>
        {editable && <div className="flex flex-wrap gap-2">
          <button disabled={pending} className="rounded bg-emerald-800 px-3 py-2 text-sm text-white disabled:opacity-50">
            {pending ? "Guardando…" : "Guardar factores y costos"}</button>
          <Link href={`/recibos/${receipt.id}`} className="rounded border px-3 py-2 text-sm">Vista cliente</Link>
        </div>}
      </form>
      {editable && <div className="flex flex-wrap items-center gap-2">
        <form action={emitAction}><input type="hidden" name="receipt_id" value={receipt.id} />
          <button disabled={emitPending || receipt.hasPendingPrices || !complete || hasUnsavedChanges}
            className="rounded bg-slate-900 px-3 py-2 text-sm text-white disabled:opacity-50">
            {emitPending ? "Emitiendo…" : "Emitir recibo"}</button></form>
        <form action={voidAction} className="flex gap-2">
          <input type="hidden" name="receipt_id" value={receipt.id} />
          <input name="reason" placeholder="Motivo de anulación" className="h-9 rounded border px-2 text-sm" />
          <button disabled={voidPending} className="rounded border px-3 text-sm">Anular</button>
        </form>
        {hasUnsavedChanges && <span className="text-xs text-amber-700">Guarda los cambios antes de emitir.</span>}
      </div>}
    </div>
    {!hideMonthlySummary && <aside className="self-start rounded-lg border p-3 text-sm">
      <label className="block text-xs font-medium">Resumen mensual
        <input type="month" value={month} onChange={(event) => setMonth(event.target.value)}
          className="mt-1 block h-8 w-full rounded border px-2" /></label>
      <div className="mt-3 space-y-2">
        {monthly.map((item) => {
          const knownCost = item.costTotalPrecise ?? (item.lines.every((line) => line.purchaseCostTotal !== null)
            ? item.lines.reduce((sum, line) => sum + (line.purchaseCostTotal ?? 0), 0) : null);
          const profit = knownCost === null ? null : new Decimal(item.saleTotalPrecise ?? item.totalAmount)
            .minus(knownCost).toString();
          const margin = profit === null || new Decimal(item.saleTotalPrecise ?? item.totalAmount).isZero()
            ? null : new Decimal(profit).div(item.saleTotalPrecise ?? item.totalAmount).times(100).toString();
          return <Link key={item.id} href={`/recibos/${item.id}`} className="block border-b pb-2">
            <span className="font-mono text-xs">{item.orders.map((order) => order.orderReference).join(", ")} · {item.number}</span>
            <span className="block text-xs text-muted-foreground">{(item.periodEnd ?? item.issuedAt ?? "").slice(0, 10)} · {item.paymentStatus.toUpperCase()}</span>
            <span className="block">Venta {money(item.saleTotalPrecise ?? item.totalAmount)} · Utilidad {profit === null ? "Sin costo histórico" : money(profit)} · {margin === null ? "—" : `${money(margin)}%`}</span>
          </Link>;
        })}
        {!monthly.length && <p className="text-muted-foreground">Sin recibos emitidos en este mes.</p>}
      </div>
      {monthlyKnown.length !== monthly.length && <p className="mt-2 text-xs text-amber-700">Hay recibos históricos sin costo; no se incluyen en el total de utilidad.</p>}
      <div className="mt-3 border-t pt-2 font-semibold">Venta {money(monthlyAmounts.saleTotal)} Bs<br />
        Utilidad {money(monthlyAmounts.profitTotal)} Bs<br />Margen {money(monthlyAmounts.marginPercent)}%</div>
    </aside>}
    {calculationLine && <CalculationDialog key={calculationLine.id} line={calculationLine}
      lines={receipt.lines} onSelect={setCalculationLine}
      draft={drafts[calculationLine.id] ?? initialDraft(calculationLine, editable)} issued={!editable}
      onClose={() => setCalculationLine(null)} />}
    {overridingFifoLine && (
      <OverrideFifoModal
        receiptId={receipt.id}
        line={overridingFifoLine}
        onClose={() => setOverridingFifoLine(null)}
      />
    )}
  </div>;
}

function OverrideFifoModal({
  receiptId,
  line,
  onClose,
}: {
  receiptId: string;
  line: QbReceiptLine;
  onClose: () => void;
}) {
  const [state, action, pending] = useActionState(overrideQbReceiptFifoCostAction, {
    success: false,
  });

  return (
    <div role="dialog" aria-modal="true" className="fixed inset-0 z-50 flex items-center justify-center bg-black/50 p-4">
      <div className="w-full max-w-md rounded-lg border bg-white p-5 shadow-xl">
        <h3 className="text-base font-semibold text-slate-900">
          Corrección excepcional de costo FIFO
        </h3>
        <p className="mt-1 text-xs text-muted-foreground">
          {line.productName} ({line.productCode ?? "—"}) · Unidad: {line.baseUnitSymbol}
        </p>

        <div className="mt-3 rounded border border-amber-200 bg-amber-50 p-2.5 text-xs text-amber-900">
          <p className="font-semibold">
            Tarifa actual calculada por FIFO: Bs {money(line.costBaseUnitSnapshot)}/{line.baseUnitSymbol}
          </p>
          {line.fifoLotsSummary && (
            <p className="mt-0.5 text-xs text-slate-700">{line.fifoLotsSummary}</p>
          )}
          <p className="mt-1 text-xs text-amber-800">
            Esta acción anula la tarifa calculada por lotes exclusivamente para este recibo y registra una auditoría con el motivo. No modifica inventario ni consumos FIFO de bodega.
          </p>
        </div>

        {state.message && (
          <p
            role="status"
            className={`mt-2 rounded border px-2 py-1 text-xs ${
              state.success
                ? "border-emerald-300 bg-emerald-50 text-emerald-800"
                : "border-red-300 bg-red-50 text-red-800"
            }`}
          >
            {state.message}
          </p>
        )}

        <form action={action} className="mt-3 space-y-3">
          <input type="hidden" name="receipt_id" value={receiptId} />
          <input type="hidden" name="line_id" value={line.id} />
          <div>
            <label className="block text-xs font-medium text-slate-700">
              Nueva tarifa de costo (Bs/{line.baseUnitSymbol})
            </label>
            <input
              name="new_cost"
              type="number"
              step="any"
              min="0.00000001"
              required
              placeholder="Ej. 13.50"
              className="mt-1 h-9 w-full rounded border px-2 text-sm"
            />
          </div>
          <div>
            <label className="block text-xs font-medium text-slate-700">
              Motivo de la corrección (auditoría obligatoria, mín. 3 caracteres)
            </label>
            <textarea
              name="reason"
              rows={3}
              minLength={3}
              maxLength={500}
              required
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
              disabled={pending}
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


function CalculationDialog({ line, draft, issued, onClose, lines, onSelect }: {
  line: QbReceiptLine; lines: QbReceiptLine[]; onSelect: (line: QbReceiptLine) => void;
  draft: Draft; issued: boolean; onClose: () => void;
}) {
  const [simulation, setSimulation] = useState(false);
  const [local, setLocal] = useState<Draft>({ ...draft });
  const result = linePreview(line, simulation ? local : draft, issued && !simulation);
  const factors = simulation ? local : draft;
  const quantity = line.deliveredBaseQuantity;
  return <Dialog open onOpenChange={open => { if (!open) onClose(); }}>
    <DialogContent className="max-h-[90dvh] overflow-y-auto sm:max-w-2xl">
      <DialogTitle>Ver cálculos</DialogTitle>
      <DialogDescription>{issued ? "Valores históricos del recibo emitido." : "Vista previa del borrador."} La simulación se descarta al cerrar.</DialogDescription>
      <label className="grid gap-1 text-sm">Producto<select className="rounded border p-2" value={line.id} onChange={event=>onSelect(lines.find(item=>item.id===event.target.value)!)}>{lines.map(item=><option key={item.id} value={item.id}>{item.productName} · {item.orderReference}</option>)}</select></label>
      <div className="space-y-3 text-sm">
        <p>Origen del costo: {line.costSource ?? "Pendiente"}. {line.fifoLotsSummary}</p>
        <p>Entrega: {qty(quantity)} {line.baseUnitSymbol}. Comercial: {commercialQuantity(line)}.</p>
        <p>{line.actualWeightKilograms != null ? `Peso medido: ${qty(line.actualWeightKilograms)} KG` : line.deliveredWeightKilograms != null ? `Equivalente físico de la entrega: ${qty(line.deliveredWeightKilograms)} KG; no es un nuevo pesaje.` : "No existe equivalencia física por peso verificable."}</p>
        <label className="flex items-center gap-2"><input type="checkbox" checked={simulation} onChange={event => setSimulation(event.target.checked)} />Simular sin guardar</label>
        {simulation && <div className="grid grid-cols-2 gap-3 rounded border bg-amber-50 p-3">
          {([['cost','Costo por unidad física'],['distance','Distancia %'],['exigency','Exigencia %'],['weather','Clima %'],['extraordinary','Extraordinario %']] as const).map(([field,label]) => <label key={field}>{label}<input type="number" min="0" step="any" value={local[field]} className="mt-1 w-full rounded border bg-white p-2 text-base" onChange={event => setLocal({...local,[field]:event.target.value})} /></label>)}
          <p className="col-span-2">Simulación temporal: no cambia costos FIFO, tarifas ni este recibo.</p>
        </div>}
        {result ? <CalculationBreakdown line={line} result={result} factors={factors} /> : <p>Completa los importes pendientes del recibo para consultar sus cálculos.</p>}
      </div>
    </DialogContent>
  </Dialog>;
}

function CalculationBreakdown({line,result,factors}:{line:QbReceiptLine;result:NonNullable<ReturnType<typeof linePreview>>;factors:Draft}){
 const q=line.deliveredBaseQuantity,unit=line.baseUnitSymbol;
 const reference=receiptReferenceAmounts(line,result);
 const entry=(title:string,purpose:string,formula:string,values:string)=><section className="rounded border bg-slate-50 p-3"><h3 className="font-semibold">{title}</h3><p className="text-xs text-slate-600">{purpose}</p><p className="mt-1 text-xs">{formula}</p><p className="font-medium tabular-nums">{values}</p></section>;
 return <div className="grid gap-2 sm:grid-cols-2">
 {entry("Costo unitario","Costo aplicado a la cantidad física entregada; conserva su origen FIFO o manual.","Costo total ÷ cantidad física",`${money(result.costTotal)} ÷ ${qty(q)} = ${money(result.costBaseUnit)} Bs/${unit}`)}
 {entry("Costo referencial por arroba","Equivalente informativo de esta entrega, sin modificar FIFO.",line.commercialArrobaQuantity?"Costo total ÷ ARROBAS entregadas":"Costo total ÷ cantidad física × factor por arroba",reference.costPerArroba===null?"Sin equivalencia comercial verificable":line.commercialArrobaQuantity?`${money(result.costTotal)} ÷ ${qty(line.commercialArrobaQuantity)} ARROBA = ${money(reference.costPerArroba)} Bs/@`:`${money(result.costTotal)} ÷ ${qty(q)} × ${qty(line.costArrobaFactor)} = ${money(reference.costPerArroba)} Bs/@`)}
 {entry("Precio referencial por arroba","Equivalente de la venta de esta misma cantidad entregada.",line.commercialArrobaQuantity?"Venta total ÷ ARROBAS entregadas":"Venta total ÷ cantidad física × factor por arroba",reference.salePerArroba===null?"Sin equivalencia comercial verificable":line.commercialArrobaQuantity?`${money(result.saleTotal)} ÷ ${qty(line.commercialArrobaQuantity)} ARROBA = ${money(reference.salePerArroba)} Bs/@`:`${money(result.saleTotal)} ÷ ${qty(q)} × ${qty(line.arrobaFactor)} = ${money(reference.salePerArroba)} Bs/@`)}
 {([['distance','Distancia'],['exigency','Exigencia'],['weather','Clima'],['extraordinary','Extraordinarios']] as const).map(([key,title])=><div key={key}>{entry(`Factor de ${title.toLowerCase()}`,"Porcentaje aplicado según el recibo, sin cambiar la tarifa maestra.","Porcentaje registrado",`${factors[key]}%`)}</div>)}
 {entry("Factores y factor total","Distancia, exigencia, clima y extraordinarios aplicados a esta línea.","Distancia + exigencia + clima + extraordinarios",`${factors.distance}% + ${factors.exigency}% + ${factors.weather}% + ${factors.extraordinary}% = ${qty(Number(result.factorTotalPct))}%`)}
 {entry("Tarifa de venta","Tarifa comercial aprobada o costo con factores; los pedidos por Bs conservan su importe fijo.",line.commercialTariffUnitSnapshot?"Tarifa aprobada × (1 + factor total / 100)":"Costo unitario × (1 + factor total / 100)",line.inputMode==="amount_bs"?`Venta fija: Bs ${money(result.saleTotal)}`:`${money(line.commercialTariffUnitSnapshot?line.basePriceUsed:result.costBaseUnit)} × (1 + ${qty(Number(result.factorTotalPct))}/100) = ${money(result.unitSale)} Bs/${line.commercialTariffUnitSnapshot??unit}`)}
 {entry("Costo total","Costo correspondiente a la cantidad efectivamente entregada.","Cantidad física × costo unitario",`${qty(q)} × ${money(result.costBaseUnit)} = Bs ${money(result.costTotal)}`)}
 {entry("Venta total","Importe del recibo; respeta tarifas comerciales y ventas fijas.","Cantidad facturada × tarifa de venta",`${qty(line.commercialTariffUnitSnapshot?line.commercialQuantitySnapshot:q)} × ${money(result.unitSale)} = Bs ${money(result.saleTotal)}`)}
 {entry("Utilidad unitaria","Utilidad por unidad física entregada.","(Venta total − costo total) ÷ cantidad física",`(${money(result.saleTotal)} − ${money(result.costTotal)}) ÷ ${qty(q)} = Bs ${money(result.unitProfit)}/${unit}`)}
 {entry("Utilidad total","Diferencia total entre venta y costo.","Venta total − costo total",`${money(result.saleTotal)} − ${money(result.costTotal)} = Bs ${money(result.profitTotal)}`)}
 </div>;
}
