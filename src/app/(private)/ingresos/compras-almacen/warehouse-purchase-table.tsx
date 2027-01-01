"use client";

import { commercialLabelKey, commonCommercialLabels, previousPurchaseEstimate, type CommercialObservation } from "@/lib/units/commercial-memory";
import { useMemo, useRef, useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import Link from "next/link";

import { savePhysicalWarehousePurchaseAction } from "@/lib/warehouse-purchases/physical-actions";
import { createQbMerchandiseReceiptAction } from "@/lib/qb-ingresos/actions";
import { annulWarehousePurchaseDraftAction, confirmWarehousePurchaseAction, rectifyConfirmedWarehousePurchaseAction, updateWarehousePurchaseAction } from "@/lib/warehouse-purchases/actions";
import type { WarehouseOperatingExpense, WarehousePurchase } from "@/lib/warehouse-purchases/data";
import { calculatedPurchaseReference, measuredPurchaseReference, normalizedPurchasePhysicalQuantity, purchaseReferenceSource, purchaseTotal } from "@/lib/warehouse-purchases/model";
import { getUnmeasuredWarehousePurchaseOptions, getWarehousePurchaseUnits } from "@/lib/warehouse-purchases/allowed-units";

import { WarehouseExpenseSection } from "./warehouse-expense-section";

type Product = { id: string; name: string; matrixColor: string | null; baseUnitId: string | null; baseDimensionId: string | null; baseDimensionCode: string | null; baseFactorToBase: number | null; hasPhysicalBase: boolean };
type Unit = { id: string; name: string; symbol: string; dimensionId: string; dimensionCode: string; factorToBase: number; isActive: boolean };
type AllowedUnit = { id: string; productId: string; context: string; unitId: string | null; presentationId: string | null; isActive: boolean };
type Presentation = { id: string; productId: string; name: string; symbol: string; baseUnitId: string; baseQuantity: number; conversionFactorToBase: number; isActive: boolean; allowPurchase: boolean };
const canLoadPhysical = (unit:Unit) => unit.isActive && unit.factorToBase>0 && (unit.dimensionCode==="peso" || (unit.dimensionCode==="unidad" && unit.symbol==="UNIDAD") || (unit.dimensionCode==="volumen" && ["L","LITRO"].includes(unit.symbol)));
const UNMEASURED_COMMERCIAL = "commercial:unmeasured";
type Draft = { id: number; productId: string; purchaseOptionId: string; commercialLabel: string; quantity: string; unitPrice: string; referenceUnitId: string; referencePrice: string; referenceMode: "auto" | "manual"; effectiveQuantity: string; effectiveUnitId: string; observedWeight: string; observedWeightUnitId: string; notes: string };

const newDraft = (id: number): Draft => ({ id, productId: "", purchaseOptionId: "", commercialLabel: "", quantity: "", unitPrice: "", referenceUnitId: "", referencePrice: "", referenceMode: "auto", effectiveQuantity: "", effectiveUnitId: "", observedWeight: "", observedWeightUnitId: "", notes: "" });
const money = (value: number | null) => value === null ? "—" : new Intl.NumberFormat("es-BO", { minimumFractionDigits: 2, maximumFractionDigits: 2 }).format(value);

export function WarehousePurchaseTable({ observations = [], date, rows, expenses, products, units, allowedUnits, presentations, canManage, canRectifyConfirmed, canConfigureUnits, showExpenses }: {
  observations?: CommercialObservation[];
  date: string; rows: WarehousePurchase[]; expenses: WarehouseOperatingExpense[]; products: Product[]; units: Unit[];
  allowedUnits: AllowedUnit[]; presentations: Presentation[]; canManage: boolean; canRectifyConfirmed: boolean; canConfigureUnits: boolean; showExpenses: boolean;
}) {
  const router = useRouter();
  const [pending, startTransition] = useTransition();
  const [message, setMessage] = useState<{ text: string; success: boolean } | null>(null);
  const [drafts, setDrafts] = useState<Draft[]>([]);
  const [nextId, setNextId] = useState(1);
  const [pickerId, setPickerId] = useState<number | null>(null);
  const [search, setSearch] = useState("");
  const [confirmId, setConfirmId] = useState<string | null>(null);
  const [rowSearch, setRowSearch] = useState("");
  const [rowStatusFilter, setRowStatusFilter] = useState<"all" | "borrador" | "confirmado" | "pending_measure">("all");
  const productPickerTriggers = useRef(new Map<number, HTMLButtonElement>());

  const unitById = useMemo(() => new Map(units.map((unit) => [unit.id, unit])), [units]);
  const presentationById = useMemo(() => new Map(presentations.map((item) => [item.id, item])), [presentations]);
  const referenceUnits = units.filter((unit) => unit.isActive && unit.dimensionCode !== "legacy_dump" && unit.factorToBase > 0 && !["BS", "BOB"].includes(unit.symbol.toUpperCase()));
  const normalizedSearch = search.trim().toLocaleLowerCase("es");
  const filteredProducts = normalizedSearch ? products.filter((product) => product.name.toLocaleLowerCase("es").includes(normalizedSearch)) : [];
  const normalizedRowSearch = rowSearch.trim().normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase();
  const visibleRows = useMemo(() => rows.filter((row) => {
    if (rowStatusFilter === "borrador" && row.status !== "borrador") return false;
    if (rowStatusFilter === "confirmado" && row.status !== "confirmado") return false;
    if (rowStatusFilter === "pending_measure" && (row.status !== "borrador" || row.actualBaseQuantityRecorded)) return false;
    if (!normalizedRowSearch) return true;
    const text = `${row.productName} ${row.unitLabel} ${row.notes}`.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase();
    return text.includes(normalizedRowSearch);
  }), [rows, rowStatusFilter, normalizedRowSearch]);
  const sheetTotal = rows.reduce((sum, row) => sum + (row.total ?? 0), 0);

  function updateDraft(id: number, patch: Partial<Draft>) {
    setDrafts((current) => current.map((draft) => draft.id === id ? { ...draft, ...patch } : draft));
  }

  function unitLabel(allowed: AllowedUnit) {
    if (allowed.unitId) {
      const unit = unitById.get(allowed.unitId);
      return unit ? `${unit.name} (${unit.symbol})` : "Unidad";
    }
    const presentation = presentationById.get(allowed.presentationId ?? "");
    return presentation ? `${presentation.name} (${presentation.symbol})` : "Presentación";
  }

  function purchaseOptionsFor(productId: string) {
    const product = products.find((item) => item.id === productId);
    return getWarehousePurchaseUnits({
      productId,
      baseUnitId: product?.baseUnitId ?? null,
      baseDimensionId: product?.baseDimensionId ?? null,
      baseDimensionCode: product?.baseDimensionCode ?? null,
      baseFactorToBase: product?.baseFactorToBase ?? null,
      allowedUnits,
      units,
      presentations,
    });
  }

  function purchaseOptionLabel(optionId: string, productId: string) {
    const option = purchaseOptionsFor(productId).find((item) => item.id === optionId);
    if (option?.unitId) {
      const unit = unitById.get(option.unitId);
      return unit ? `${unit.name} (${unit.symbol})` : "Unidad física";
    }
    const allowed = allowedUnits.find((item) => item.id === option?.allowedUnitId);
    return allowed ? unitLabel(allowed) : "Presentación";
  }

  function referenceFor(draft: Draft) {
    const option = purchaseOptionsFor(draft.productId).find((item) => item.id === draft.purchaseOptionId);
    const product = products.find(item => item.id === draft.productId);
    if (draft.effectiveQuantity.trim()) return measuredPurchaseReference(draft.unitPrice, draft.quantity,
      draft.effectiveQuantity, unitById.get(draft.effectiveUnitId || product?.baseUnitId || ""), unitById.get(draft.referenceUnitId), unitById.get(draft.effectiveUnitId || product?.baseUnitId || ""));
    return calculatedPurchaseReference(draft.unitPrice,
      purchaseReferenceSource(draft.productId, option, units, presentations), unitById.get(draft.referenceUnitId));
  }

  function saveDraft(draft: Draft) {
    const auto = referenceFor(draft);
    const referencePrice = draft.referenceMode === "auto" ? auto?.toString() ?? "" : draft.referencePrice;
    const commercialLabel = draft.purchaseOptionId.startsWith("commercial:") ? draft.commercialLabel.trim() : "";
    const option = purchaseOptionsFor(draft.productId).find((item) => item.id === draft.purchaseOptionId);
    // Commercial-only choices persist a label without sending a physical unit.
    if (!option && !commercialLabel) return;
    const form = new FormData();
    Object.entries({
      receipt_date: date, reference_code: "HOJA-COMPRAS-ALMACEN", supplier_name: "",
      product_id: draft.productId, allowed_unit_id: option?.allowedUnitId ?? "", purchase_unit_id: option?.allowedUnitId ? "" : option?.unitId ?? "", commercial_label: commercialLabel, source_quantity: draft.quantity,
      unit_cost: draft.unitPrice, requires_classification: "false", notes: draft.notes,
      reference_unit_id: draft.referenceUnitId, reference_price: referencePrice,
      reference_price_origin: draft.referenceMode === "auto" && auto !== null ? "calculated" : referencePrice !== "" ? "manual" : "",
      effective_quantity: draft.effectiveQuantity, effective_unit_id: draft.effectiveQuantity ? draft.effectiveUnitId || products.find(item => item.id === draft.productId)?.baseUnitId || "" : "",
      observed_weight_value: draft.observedWeight, observed_weight_unit_id: draft.observedWeight ? draft.observedWeightUnitId : "",
      warehouse_purchase: "true",
    }).forEach(([key, value]) => form.set(key, value));
    const selectedPhysical=unitById.get(draft.effectiveUnitId);
    const independent=Boolean(draft.effectiveQuantity && selectedPhysical && canLoadPhysical(selectedPhysical));
    form.set("physical_commercial_label",commercialLabel || (option?.unitId ? unitById.get(option.unitId)?.symbol : option?.presentationId ? presentationById.get(option.presentationId)?.symbol : undefined) || purchaseOptionLabel(draft.purchaseOptionId,draft.productId));
    startTransition(async () => {
      let result;
      try { result = independent ? await savePhysicalWarehousePurchaseAction(form) : await createQbMerchandiseReceiptAction({ success: false }, form); }
      catch { setMessage({text:"No se pudo comprobar el guardado. Conservamos tus datos; recarga y revisa los borradores antes de reintentar.",success:false}); return; }
      setMessage({ text: result.message ?? "", success: result.success });
      if (result.success) {
        setDrafts((current) => current.filter((item) => item.id !== draft.id));
        router.refresh();
      }
    });
  }

  function updatePurchase(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const form = new FormData(event.currentTarget);
    startTransition(async () => {
      let result;
      try { result = await updateWarehousePurchaseAction(form); }
      catch { setMessage({text:"No se pudo comprobar la actualización. Recarga y revisa la compra antes de reintentar.",success:false}); return; }
      setMessage({ text: result.message ?? "", success: result.success });
      if (result.success) router.refresh();
    });
  }

  function annulPurchase(receiptId: string) {
    if (!window.confirm("¿Anular este borrador de compra? No se eliminará su registro de auditoría.")) return;
    const form = new FormData();
    form.set("id", receiptId);
    form.set("reason", "Borrador anulado desde la Hoja de Compras.");
    startTransition(async () => {
      const result = await annulWarehousePurchaseDraftAction(form);
      setMessage({ text: result.message ?? "", success: result.success });
      if (result.success) router.refresh();
    });
  }

  function confirmPurchase() {
    if (!confirmId) return;
    const form = new FormData();
    form.set("id", confirmId);
    form.set("confirmation", "CONFIRMAR");
    startTransition(async () => {
      const result = await confirmWarehousePurchaseAction(form);
      setMessage({ text: result.message ?? "", success: result.success });
      if (result.success) { setConfirmId(null); router.refresh(); }
    });
  }

  return <div className="space-y-4">
    <div className="flex flex-wrap items-end justify-between gap-3 print:hidden">
      <form action="/ingresos/compras-almacen" className="flex flex-wrap items-end gap-2">
        <label className="text-sm font-medium">Fecha de compras<br /><input type="date" name="date" defaultValue={date} className="mt-1 rounded-lg border px-3 py-2" /></label>
        <button className="rounded-lg bg-slate-800 px-4 py-2 text-sm text-white">Ver fecha</button>
      </form>
      <div className="flex gap-2">
        {showExpenses ? <a href={`/api/ingresos/compras-almacen.xlsx?date=${encodeURIComponent(date)}`} className="rounded-lg border px-3 py-2 text-sm hover:bg-muted">Descargar Excel</a> : null}
        <button type="button" onClick={() => window.print()} className="rounded-lg border px-3 py-2 text-sm hover:bg-muted">Imprimir</button>
      </div>
    </div>
    {message?.text ? <p role={message.success ? "status" : "alert"} className={`rounded-lg px-3 py-2 text-sm print:hidden ${message.success ? "bg-emerald-50 text-emerald-900" : "bg-rose-50 text-rose-900"}`}>{message.text}</p> : null}
    <section className="rounded-2xl border bg-white p-3 shadow-sm sm:p-4">
      <div className="mb-2.5 flex flex-wrap items-center justify-between gap-2">
        <div className="flex flex-wrap items-center gap-3">
          <div>
            <h2 className="text-sm font-semibold">Hoja de compras · {date}</h2>
            <p className="text-[11px] text-muted-foreground">{rows.length} guardada(s) · {drafts.length} en edición</p>
          </div>
          {canManage ? <button type="button" onClick={() => { setDrafts((current) => [...current, newDraft(nextId)]); setNextId((id) => id + 1); }} className="rounded-lg border border-emerald-700 bg-emerald-50 px-2.5 py-1.5 text-xs font-semibold text-emerald-900 hover:bg-emerald-100 print:hidden">+ Nueva compra</button> : null}
        </div>
        <div className="flex flex-wrap items-center gap-2 print:hidden">
          <input type="search" value={rowSearch} onChange={(event) => setRowSearch(event.target.value)} placeholder="Filtrar compras…" aria-label="Filtrar compras guardadas" className="h-8 w-44 rounded-lg border px-2 text-xs" />
          <select aria-label="Filtrar compras por estado" value={rowStatusFilter} onChange={(event) => setRowStatusFilter(event.target.value as typeof rowStatusFilter)} className="h-8 rounded-lg border bg-white px-2 text-xs">
            <option value="all">Todos ({rows.length})</option>
            <option value="borrador">Borradores</option>
            <option value="pending_measure">Pendiente medir</option>
            <option value="confirmado">Confirmados</option>
          </select>
          {showExpenses ? <strong className="text-sm tabular-nums">Total Bs {money(sheetTotal)}</strong> : null}
        </div>
      </div>
      <div className="overflow-x-auto rounded-lg border">
        <table className="w-full min-w-[1060px] border-collapse text-xs">
          <thead className="sticky top-0 z-10 bg-slate-100 text-left text-[11px] uppercase"><tr>
            <th className="w-8 border-r px-1.5 py-1.5">N°</th><th className="min-w-44 border-r px-2 py-1.5">Descripción</th><th className="min-w-36 border-r px-2 py-1.5">Ud compra</th>
            <th className="w-20 border-r px-2 py-1.5 text-right">Cant.</th><th className="w-24 border-r px-2 py-1.5 text-right">PU compra Bs</th>{showExpenses ? <th className="w-24 border-r px-2 py-1.5 text-right">Total Bs</th> : null}
            <th className="min-w-44 border-r px-2 py-1.5">PU referencial</th><th className="min-w-40 border-r px-2 py-1.5">Observaciones</th><th className="min-w-44 border-r px-2 py-1.5">Cargar stock</th><th className="w-40 px-2 py-1.5 print:hidden">Estado / acción</th>
          </tr></thead>
          <tbody>
            {visibleRows.map((row, index) => {
              const options = purchaseOptionsFor(row.productId).filter((option) => option.allowedUnitId !== null)
                .map((option) => ({ id: option.allowedUnitId as string, label: purchaseOptionLabel(option.id, row.productId) }));
              if (row.allowedUnitId && !options.some((option) => option.id === row.allowedUnitId)) options.push({ id: row.allowedUnitId, label: row.unitLabel });
              return <FragmentRow key={`${row.id}:${row.updatedAt}`} row={row} index={index} productColor={products.find((product) => product.id === row.productId)?.matrixColor ?? null} products={products} units={units} allowedUnits={allowedUnits} presentations={presentations} purchaseOptions={options} referenceUnits={referenceUnits} pending={pending} canManage={canManage} canRectifyConfirmed={canRectifyConfirmed} showFinancialTotals={showExpenses} onUpdate={updatePurchase} onConfirm={setConfirmId} onAnnul={annulPurchase} onRectified={(text) => setMessage({ text, success: true })} />;
            })}
            {drafts.map((draft, index) => {
              const product = products.find((item) => item.id === draft.productId);
              const purchaseUnits = purchaseOptionsFor(draft.productId);
              const hasPhysicalBase = Boolean(product?.baseUnitId);
              const physicalUnits = units.filter(canLoadPhysical);
              const measuredUnit = unitById.get(draft.effectiveUnitId || product?.baseUnitId || "");
              const source = purchaseReferenceSource(draft.productId, purchaseUnits.find(option => option.id === draft.purchaseOptionId), units, presentations);
              const estimated = source && product?.baseFactorToBase && Number(draft.quantity) > 0
                ? Number(draft.quantity) * source.factorToBase / product.baseFactorToBase : null;
              const measuredTarget = physicalUnits.find(u=>u.dimensionId===measuredUnit?.dimensionId && u.factorToBase===1);
              const measuredBase = normalizedPurchasePhysicalQuantity(draft.effectiveQuantity,measuredUnit,measuredTarget);
              const auto = referenceFor(draft);
              const referencePrice = draft.referenceMode === "auto" ? auto?.toString() ?? "" : draft.referencePrice;
              const total = draft.quantity !== "" && draft.unitPrice !== "" ? purchaseTotal(Number(draft.quantity), Number(draft.unitPrice)) : 0;
              const previousLabels = observations.filter(item=>item.productId===draft.productId);
              const historicalEstimate = previousPurchaseEstimate(observations,draft.productId,draft.commercialLabel,Number(draft.quantity),product?.baseUnitId ?? "");
              const commercialOptions = hasPhysicalBase ? getUnmeasuredWarehousePurchaseOptions(draft.productId, allowedUnits, units, purchaseUnits) : [];
              const measurementValid = !draft.effectiveQuantity || (Number(draft.effectiveQuantity)>0 && !!measuredUnit && canLoadPhysical(measuredUnit));
              const documentedValid = !draft.observedWeight || (Number(draft.observedWeight) > 0 && !!draft.observedWeightUnitId);
              const valid = measurementValid && documentedValid && !!draft.productId && !!draft.purchaseOptionId && (draft.purchaseOptionId !== UNMEASURED_COMMERCIAL || draft.commercialLabel.trim().length > 0) && Number(draft.quantity) > 0 && draft.unitPrice !== "" && Number(draft.unitPrice) >= 0;
              return <tr key={draft.id} className="border-t bg-emerald-50/40 align-top print:hidden">
                <td className="border-r p-2">{rows.length + index + 1}</td>
                <td className="border-r p-2"><button ref={(element) => { if (element) productPickerTriggers.current.set(draft.id, element); else productPickerTriggers.current.delete(draft.id); }} type="button" onClick={() => { setPickerId(draft.id); setSearch(""); }} style={product?.matrixColor ? { borderLeft: `4px solid ${product.matrixColor}`, backgroundColor: `color-mix(in srgb, ${product.matrixColor} 16%, white)` } : undefined} className="w-full rounded-md border bg-white px-2 py-2 text-left font-medium text-slate-950 hover:border-emerald-700 focus-visible:outline-2 focus-visible:outline-emerald-700 print:[print-color-adjust:exact]">{product?.name ?? "Seleccionar producto…"}</button></td>
                <td className="border-r p-2"><select aria-label={`Unidad de compra fila ${index + 1}`} value={draft.purchaseOptionId} onChange={(event) => updateDraft(draft.id, { purchaseOptionId: event.target.value, commercialLabel: commercialOptions.find((option) => option.id === event.target.value)?.label ?? (event.target.value.startsWith("commercial:") ? event.target.value.slice(11) : "") })} disabled={!product || (purchaseUnits.length === 0 && !hasPhysicalBase)} className="w-full rounded-md border bg-white px-2 py-2 disabled:bg-slate-100"><option value="">{purchaseUnits.length ? "Seleccionar" : "Sin unidades físicas compatibles"}</option>{purchaseUnits.map((unit) => <option key={unit.id} value={unit.id}>{purchaseOptionLabel(unit.id, draft.productId)}</option>)}{commercialOptions.map((option) => <option key={option.id} value={option.id}>{option.label} (comercial)</option>)}{hasPhysicalBase ? <>{[...new Set([...previousLabels.map(item=>item.label),...commonCommercialLabels])].filter(label=>!commercialOptions.some(option=>commercialLabelKey(option.label)===label) && !purchaseUnits.some(option=>commercialLabelKey(unitById.get(option.unitId ?? "")?.symbol ?? presentationById.get(option.presentationId ?? "")?.symbol ?? "")===label)).map(label=><option key={label} value={`commercial:${label}`}>{label}</option>)}<option value={UNMEASURED_COMMERCIAL}>Escribir otra unidad…</option></> : null}</select>{draft.purchaseOptionId === UNMEASURED_COMMERCIAL ? <><label className="mt-1 block text-xs font-medium text-slate-700" htmlFor={`commercial-label-${draft.id}`}>Unidad comercial</label><input id={`commercial-label-${draft.id}`} list="common-commercial-presentations" aria-label={`Nombre de presentación comercial fila ${index + 1}`} value={draft.commercialLabel} onChange={(event) => updateDraft(draft.id, { commercialLabel: event.target.value })} maxLength={120} placeholder="Ej.: CARGA, SACO o CAJA" className="mt-1 w-full rounded-md border px-2 py-1.5" /><p className="mt-1 max-w-48 text-xs text-amber-800">Registra por separado la cantidad física para cargar inventario.</p></> : draft.purchaseOptionId.startsWith("commercial:") ? <p className="mt-1 text-xs text-slate-700">La cantidad para inventario se registra por separado antes de confirmar.</p> : null}{product && purchaseUnits.length === 0 && !hasPhysicalBase ? <p role="status" className="mt-1 max-w-48 text-xs text-amber-800">Este producto no tiene una unidad física base válida. Configura la unidad de inventario antes de registrar la compra. {canConfigureUnits ? <Link className="font-semibold underline" href="/parametrizacion">Revisar configuración</Link> : "Solicita al administrador que revise la unidad de inventario."}</p> : null}</td>
                <td className="border-r p-2"><input aria-label={`Cantidad fila ${index + 1}`} type="number" min="0.000001" step="any" value={draft.quantity} onChange={(event) => updateDraft(draft.id, { quantity: event.target.value })} className="w-full rounded-md border px-2 py-2 text-right" /></td>
                <td className="border-r p-2"><input aria-label={`Precio unitario fila ${index + 1}`} type="number" min="0" step="any" value={draft.unitPrice} onChange={(event) => updateDraft(draft.id, { unitPrice: event.target.value })} className="w-full rounded-md border px-2 py-2 text-right" /></td>
                {showExpenses ? <td className="border-r p-2 text-right font-medium">{money(Number.isFinite(total) ? total : 0)}</td> : null}
                <td className="border-r p-2"><div className="flex gap-1"><select aria-label={`Unidad de referencia fila ${index + 1}`} value={draft.referenceUnitId} onChange={(event) => updateDraft(draft.id, { referenceUnitId: event.target.value })} className="min-w-0 flex-1 rounded-md border px-1 py-2"><option value="">Sin definir</option>{referenceUnits.filter((unit) => unit.dimensionId === (measuredUnit?.dimensionId ?? product?.baseDimensionId)).map((unit) => <option key={unit.id} value={unit.id}>{unit.name} ({unit.symbol})</option>)}</select><input aria-label={`Precio referencial fila ${index + 1}`} type="number" min="0" step="any" value={referencePrice} onChange={(event) => updateDraft(draft.id, { referencePrice: event.target.value, referenceMode: "manual" })} className="w-20 rounded-md border px-1 py-2 text-right" /></div><span className="text-xs text-slate-500">{referencePrice !== "" ? `Bs ${money(Number(referencePrice))} / ${unitById.get(draft.referenceUnitId)?.symbol ?? ""} · ` : ""}{draft.referenceMode === "auto" && auto !== null ? "Calculado automáticamente" : draft.referenceMode === "manual" ? "Ingresado manualmente" : !draft.referenceUnitId ? "Referencia opcional" : "Falta una cantidad física o equivalencia compatible"}</span>{auto !== null && draft.referenceMode === "manual" ? <button type="button" onClick={() => updateDraft(draft.id, { referenceMode: "auto" })} className="ml-1 text-xs text-emerald-800 underline">Usar cálculo</button> : null}</td>
                <td className="border-r p-2"><input aria-label={`Observaciones fila ${index + 1}`} maxLength={2000} value={draft.notes} onChange={(event) => updateDraft(draft.id, { notes: event.target.value })} className="w-full rounded-md border px-2 py-2" /></td>
                <td className="border-r p-2"><div className="space-y-2">
                  <label className="block text-sm">Cantidad física recibida<input aria-label={`Cantidad física fila ${index + 1}`} type="number" min="0.000001" step="any" value={draft.effectiveQuantity} placeholder={estimated !== null ? String(estimated) : "Medición pendiente"} onChange={event => updateDraft(draft.id, {effectiveQuantity:event.target.value})} className="mt-1 w-full rounded border px-2 py-2 text-base" /></label>
                  <select aria-label={`Unidad física fila ${index + 1}`} value={draft.effectiveUnitId || product?.baseUnitId || ""} onChange={event => updateDraft(draft.id,{effectiveUnitId:event.target.value})} className="w-full rounded border p-2 text-base"><option value="">Seleccionar unidad física</option>{physicalUnits.map(unit => <option key={unit.id} value={unit.id}>{unit.symbol}</option>)}</select>
                  {estimated === null && historicalEstimate !== null && <p className="text-xs text-slate-600">Compra del {historicalEstimate.date}: aproximadamente {historicalEstimate.quantity} {unitById.get(product?.baseUnitId ?? "")?.symbol}. Solo orientación; registra lo recibido.</p>}
                  {estimated !== null && <p className="text-xs text-slate-600">{product?.baseDimensionCode === "peso" ? "Peso estimado por equivalencia" : "Cantidad estimada por equivalencia"}: {estimated} {unitById.get(product?.baseUnitId ?? "")?.symbol}. No es una medición.</p>}
                  {measuredBase !== null && <p className="text-xs text-emerald-800">Medido manualmente: {draft.effectiveQuantity} {measuredUnit?.symbol}. Ingreso previsto: {measuredBase} {measuredTarget?.symbol}. Costo físico: Bs {money(total / measuredBase)} / {measuredTarget?.symbol}.</p>}

                </div></td>
                <td className="p-2"><button type="button" disabled={!valid || pending} onClick={() => saveDraft(draft)} className="rounded-md bg-emerald-800 px-2 py-1.5 text-xs text-white disabled:opacity-50">Guardar borrador</button><button type="button" onClick={() => setDrafts((current) => current.filter((item) => item.id !== draft.id))} className="ml-1 text-xs text-slate-600 underline">Quitar</button></td>
              </tr>;
            })}
            {visibleRows.length === 0 && drafts.length === 0 ? <tr><td colSpan={showExpenses ? 10 : 9} className="p-4 text-center text-slate-500">{rows.length ? "No hay compras que coincidan con el filtro." : "No hay compras en esta fecha. Agrega una fila para comenzar."}</td></tr> : null}
          </tbody>
          {showExpenses ? <tfoot><tr className="border-t-2 bg-slate-50 font-semibold"><td colSpan={5} className="p-2 text-right">TOTAL GUARDADO</td><td className="p-2 text-right">{money(sheetTotal)}</td><td colSpan={4} /></tr></tfoot> : null}
        </table>
      </div>
      {canManage ? <button type="button" onClick={() => { setDrafts((current) => [...current, newDraft(nextId)]); setNextId((id) => id + 1); }} className="mt-3 rounded-lg border border-emerald-700 px-3 py-2 text-sm font-semibold text-emerald-900 hover:bg-emerald-50 print:hidden">+ Agregar fila</button> : null}
      <p className="mt-2 text-xs text-slate-600 print:hidden">Cantidad × PU = total comercial. Puedes guardar CARGA, SACO, CAJA u otra presentación sin equivalencia; después registra la cantidad física medida. El stock cambia únicamente al confirmar el ingreso.</p>
    </section>
    <datalist id="common-commercial-presentations"><option value="CARGA" /><option value="SACO" /><option value="CAJA" /><option value="ARROBA" /><option value="CUARTILLA" /><option value="UNIDAD" /><option value="OTRA" /></datalist>
    {showExpenses ? <WarehouseExpenseSection key={date} date={date} initialExpenses={expenses} merchandiseTotal={sheetTotal} canManage={canManage} /> : null}
    {pickerId !== null ? <WarehouseProductPicker products={filteredProducts} query={search} onQuery={setSearch} onClose={() => { const triggerId = pickerId; setPickerId(null); requestAnimationFrame(() => productPickerTriggers.current.get(triggerId)?.focus()); }} onSelect={(product) => { const triggerId = pickerId; updateDraft(triggerId, { productId: product.id, purchaseOptionId: "", commercialLabel: "", referenceUnitId: "", referencePrice: "", referenceMode: "auto", effectiveQuantity: "", effectiveUnitId: "", observedWeight: "", observedWeightUnitId: "" }); setPickerId(null); requestAnimationFrame(() => productPickerTriggers.current.get(triggerId)?.focus()); }} /> : null}
    {confirmId ? <div role="dialog" aria-modal="true" aria-label="Confirmar ingreso a stock" className="fixed inset-0 z-[80] flex items-center justify-center bg-slate-900/50 p-4 print:hidden"><div className="w-full max-w-md rounded-2xl bg-white p-5 shadow-2xl"><h3 className="text-lg font-semibold">Confirmar ingreso a stock</h3><p className="mt-2 text-sm">{rows.find((row) => row.receiptId === confirmId)?.productName}: esta compra sumará físicamente al stock una sola vez. Verifica que la cantidad medida sea correcta.</p>{message?.text && !message.success ? <p role="alert" className="mt-2 text-sm text-rose-700">{message.text}</p> : null}<div className="mt-5 flex justify-end gap-2"><button type="button" onClick={() => setConfirmId(null)} className="rounded-lg border px-3 py-2">Cancelar</button><button type="button" disabled={pending} onClick={confirmPurchase} className="rounded-lg bg-emerald-800 px-3 py-2 text-white disabled:opacity-50">Confirmar ingreso</button></div></div></div> : null}
  </div>;
}

function WarehouseProductPicker({ products, query, onQuery, onClose, onSelect }: {
  products: Product[];
  query: string;
  onQuery: (value: string) => void;
  onClose: () => void;
  onSelect: (product: Product) => void;
}) {
  const [activeIndex, setActiveIndex] = useState(-1);
  const dialogRef = useRef<HTMLDivElement>(null);
  const listRef = useRef<HTMLDivElement>(null);
  const optionRefs = useRef<Array<HTMLButtonElement | null>>([]);

  function keepTabInsideDialog(event: React.KeyboardEvent<HTMLDivElement>) {
    if (event.key === "Escape") {
      event.preventDefault();
      onClose();
      return;
    }
    if (event.key !== "Tab") return;
    const dialog = dialogRef.current;
    if (!dialog) return;
    const focusable = Array.from(dialog.querySelectorAll<HTMLElement>(
      'button:not([disabled]):not([tabindex="-1"]), input:not([disabled]), select:not([disabled]), textarea:not([disabled]), a[href], [tabindex]:not([tabindex="-1"])',
    ));
    if (!focusable.length) return;
    const first = focusable[0];
    const last = focusable[focusable.length - 1];
    if (event.shiftKey && (document.activeElement === first || !dialog.contains(document.activeElement))) {
      event.preventDefault();
      last.focus();
    } else if (!event.shiftKey && (document.activeElement === last || !dialog.contains(document.activeElement))) {
      event.preventDefault();
      first.focus();
    }
  }

  function moveActive(delta: number) {
    setActiveIndex((current) => {
      const next = current < 0
        ? delta > 0 ? 0 : products.length - 1
        : Math.max(0, Math.min(products.length - 1, current + delta));
      requestAnimationFrame(() => {
        optionRefs.current[next]?.scrollIntoView({ block: "nearest" });
      });
      return next;
    });
  }

  return <div ref={dialogRef} role="dialog" aria-modal="true" aria-label="Seleccionar producto" onKeyDown={keepTabInsideDialog} className="fixed inset-0 z-[80] flex items-center justify-center bg-slate-900/50 p-4 print:hidden"><div className="w-full max-w-xl rounded-2xl bg-white p-5 shadow-2xl"><div className="mb-3 flex items-center justify-between"><h3 className="text-lg font-semibold">Seleccionar producto</h3><button type="button" onClick={onClose} aria-label="Cerrar selector de producto" className="rounded-md border px-2 py-1">Cerrar</button></div><input autoFocus aria-label="Buscar producto" placeholder="Buscar producto…" value={query} onChange={(event) => { onQuery(event.target.value); setActiveIndex(-1); }} onKeyDown={(event) => {
    if (event.key === "ArrowDown" && products.length) { event.preventDefault(); moveActive(1); }
    else if (event.key === "ArrowUp" && products.length) { event.preventDefault(); moveActive(-1); }
    else if (event.key === "Enter" && products[activeIndex]) { event.preventDefault(); onSelect(products[activeIndex]); }
  }} className="mb-3 w-full rounded-lg border px-3 py-2" /><div ref={listRef} role="listbox" aria-label="Productos encontrados" className="max-h-80 overflow-y-auto rounded-lg border">{!query.trim() ? <p className="p-3 text-sm text-slate-500">Escribe el nombre para buscar productos.</p> : products.length === 0 ? <p className="p-3 text-sm text-slate-500">Sin coincidencias.</p> : products.map((product, index) => <button ref={(element) => { optionRefs.current[index] = element; }} key={product.id} type="button" role="option" aria-selected={index === activeIndex} tabIndex={-1} onMouseEnter={() => setActiveIndex(index)} onClick={() => onSelect(product)} className={`block w-full border-b px-3 py-2 text-left text-sm ${index === activeIndex ? "bg-emerald-50 outline outline-1 outline-emerald-700" : "hover:bg-emerald-50"}`}>{product.name}</button>)}</div></div></div>;
}

type PurchaseEdit = {
  allowedUnitId: string;
  commercialLabel: string;
  quantity: string;
  unitCost: string;
  referenceUnitId: string;
  referencePrice: string;
  referenceOrigin: "manual" | "calculated" | "";
  notes: string;
  effectiveQuantity: string;
  effectiveUnitId: string;
};

function FragmentRow({ row, index, productColor, products, units, allowedUnits, presentations, purchaseOptions, referenceUnits, pending, canManage, canRectifyConfirmed, showFinancialTotals, onUpdate, onConfirm, onAnnul, onRectified }: {
  row: WarehousePurchase;
  index: number;
  productColor: string | null;
  products: Product[];
  units: Unit[];
  allowedUnits: AllowedUnit[];
  presentations: Presentation[];
  purchaseOptions: Array<{ id: string; label: string }>;
  referenceUnits: Unit[];
  pending: boolean;
  canManage: boolean;
  canRectifyConfirmed: boolean;
  showFinancialTotals: boolean;
  onUpdate: (event: React.FormEvent<HTMLFormElement>) => void;
  onConfirm: (id: string) => void;
  onAnnul: (id: string) => void;
  onRectified: (message: string) => void;
}) {
  const formId = `edit-purchase-${row.id}`;
  const baseUnit = units.find((unit) => unit.id === row.baseUnitId);
  const compatibleUnits = units.filter(canLoadPhysical);
  const initialEdit: PurchaseEdit = {
    allowedUnitId: row.allowedUnitId ?? (row.sourceKind === "commercial_unmeasured" ? UNMEASURED_COMMERCIAL : ""),
    commercialLabel: row.commercialLabel ?? "",
    quantity: String(row.quantity),
    unitCost: row.unitPrice === null ? "" : String(row.unitPrice),
    referenceUnitId: row.referenceUnitId ?? "",
    referencePrice: row.referencePrice === null ? "" : String(row.referencePrice),
    referenceOrigin: row.referencePriceOrigin ?? (row.referencePrice === null ? "calculated" : "manual"),
    notes: row.notes,
    effectiveQuantity: row.actualBaseQuantityRecorded && baseUnit
      ? String(row.physicalInputQuantity ?? row.baseQuantity * baseUnit.factorToBase / baseUnit.factorToBase)
      : "",
    effectiveUnitId: row.physicalInputUnitId ?? row.baseUnitId,
  };
  const [edit, setEdit] = useState(initialEdit);
  const [rectificationOpen, setRectificationOpen] = useState(false);
  const savedAt = row.updatedAt;
  const changed = JSON.stringify(edit) !== JSON.stringify(initialEdit);
  const total = Number(edit.quantity) > 0 && Number(edit.unitCost) >= 0 ? purchaseTotal(Number(edit.quantity), Number(edit.unitCost)) : 0;
  const isDraft = row.status === "borrador";

  function changeEffectiveUnit(unitId: string) {
    const oldUnit = compatibleUnits.find((unit) => unit.id === edit.effectiveUnitId);
    const nextUnit = compatibleUnits.find((unit) => unit.id === unitId);
    const quantityInBase = Number(edit.effectiveQuantity || 0) * (oldUnit?.factorToBase ?? 1);
    setEdit((current) => ({ ...current, effectiveUnitId: unitId,
      effectiveQuantity: current.effectiveQuantity && nextUnit && oldUnit?.dimensionId===nextUnit.dimensionId ? String(quantityInBase / nextUnit.factorToBase) : current.effectiveQuantity }));
  }

  const sourceOption = allowedUnits.find((item) => item.id === edit.allowedUnitId && item.productId === row.productId);
  const estimateSource = purchaseReferenceSource(row.productId, sourceOption, units, presentations);
  const estimatedBaseQuantity = estimateSource && baseUnit && Number(edit.quantity) > 0
    ? Number(edit.quantity) * estimateSource.factorToBase / baseUnit.factorToBase : null;
  const fixedQuantityKnown = row.sourceKind !== "commercial_unmeasured" && estimatedBaseQuantity !== null && Math.abs(row.baseQuantity-estimatedBaseQuantity)<=0.000001;
  const normalizedEffective = normalizedPurchasePhysicalQuantity(edit.effectiveQuantity,units.find(unit => unit.id === edit.effectiveUnitId),baseUnit);
  const autoReference = edit.effectiveQuantity.trim() || edit.allowedUnitId === UNMEASURED_COMMERCIAL
    ? measuredPurchaseReference(edit.unitCost, edit.quantity, edit.effectiveQuantity, units.find((unit) => unit.id === edit.effectiveUnitId), units.find((unit) => unit.id === edit.referenceUnitId), units.find(unit=>unit.id===edit.effectiveUnitId))
    : calculatedPurchaseReference(edit.unitCost,
    purchaseReferenceSource(row.productId, sourceOption, units, presentations), units.find((unit) => unit.id === edit.referenceUnitId));
  const automatic = edit.referenceOrigin === "calculated";
  const displayedReference = automatic ? autoReference?.toString() ?? "" : edit.referencePrice;
  const referenceChanged = isDraft && automatic && autoReference !== null && autoReference !== row.referencePrice;
  const rowCells = <>
    <td className="border-r p-2">{index + 1}</td>
    <td style={productColor ? { borderLeft: `4px solid ${productColor}`, backgroundColor: `color-mix(in srgb, ${productColor} 16%, white)` } : undefined} className="border-r p-2 font-medium text-slate-950 print:[print-color-adjust:exact]">{row.productName}</td>
    <td className="border-r p-2">
      {isDraft && canManage ? <>
        <select form={formId} name="allowed_unit_id" value={edit.allowedUnitId} onChange={(event) => setEdit({ ...edit, allowedUnitId: event.target.value, commercialLabel: event.target.value === UNMEASURED_COMMERCIAL ? edit.commercialLabel || "CARGA" : "" })} className="w-full rounded-md border bg-white px-2 py-1.5" aria-label={`Unidad de compra de ${row.productName}`}>
          {purchaseOptions.map((option) => <option key={option.id} value={option.id}>{option.label}</option>)}
          <option value={UNMEASURED_COMMERCIAL}>Presentación comercial sin equivalencia</option>
        </select>
        {edit.allowedUnitId === UNMEASURED_COMMERCIAL ? <input form={formId} name="commercial_label" value={edit.commercialLabel} onChange={(event) => setEdit({ ...edit, commercialLabel: event.target.value })} maxLength={120} placeholder="Ej.: CARGA" className="mt-1 w-full rounded-md border px-2 py-1.5" aria-label="Presentación comercial" /> : null}
      </> : row.unitLabel}
    </td>
    <td className="border-r p-2 text-right">{isDraft && canManage ? <input form={formId} name="source_quantity" type="number" min="0.000001" step="any" value={edit.quantity} onChange={(event) => setEdit({ ...edit, quantity: event.target.value })} className="w-24 rounded-md border px-2 py-1.5 text-right" aria-label={`Cantidad comercial de ${row.productName}`} /> : row.quantity}</td>
    <td className="border-r p-2 text-right">{isDraft && canManage ? <input form={formId} name="unit_cost" type="number" min="0" step="any" value={edit.unitCost} onChange={(event) => setEdit({ ...edit, unitCost: event.target.value })} className="w-24 rounded-md border px-2 py-1.5 text-right" aria-label={`Precio unitario de ${row.productName}`} /> : money(row.unitPrice)}</td>
    {showFinancialTotals ? <td className="border-r p-2 text-right font-medium tabular-nums">{money(Number.isFinite(total) ? total : row.total)}</td> : null}
    <td className="border-r p-2">{isDraft && canManage ? <div className="space-y-1">
      <select form={formId} name="reference_unit_id" value={edit.referenceUnitId} onChange={(event) => setEdit({ ...edit, referenceUnitId: event.target.value, referenceOrigin: edit.referenceOrigin })} className="w-full rounded-md border px-2 py-1.5" aria-label={`Unidad referencial de ${row.productName}`}><option value="">Sin unidad</option>{units.filter((unit) => unit.id === edit.referenceUnitId || referenceUnits.some((candidate) => candidate.id === unit.id && unit.dimensionId === baseUnit?.dimensionId)).map((unit) => <option key={unit.id} value={unit.id}>{unit.name} ({unit.symbol})</option>)}</select>
      <input form={formId} name="reference_price" type="number" min="0" step="any" value={displayedReference} onChange={(event) => setEdit({ ...edit, referencePrice: event.target.value, referenceOrigin: "manual" })} className="w-full rounded-md border px-2 py-1.5 text-right" aria-label={`Precio referencial de ${row.productName}`} />
      <p className="text-xs text-slate-600">{automatic ? autoReference === null ? !edit.referenceUnitId ? "Referencia opcional" : "Falta una cantidad física o equivalencia compatible" : "Calculado automáticamente" : "Ingresado manualmente"}</p>
      {displayedReference !== "" ? <p className="text-xs">Bs {money(Number(displayedReference))} / {units.find((unit) => unit.id === edit.referenceUnitId)?.symbol}</p> : null}
      {!automatic ? <button type="button" onClick={() => setEdit({ ...edit, referenceOrigin: "calculated" })} className="text-xs text-emerald-800 underline">Volver al cálculo automático</button> : null}
    </div> : <><p>{row.referencePrice === null ? "—" : `Histórico guardado: Bs ${money(row.referencePrice)} / ${units.find((unit) => unit.id === row.referenceUnitId)?.symbol ?? "UD"}`}</p><p className="text-xs text-slate-500">{row.referencePriceOrigin === "manual" ? "Ingresado manualmente" : "Referencia histórica"}</p>{autoReference !== null ? <p className="text-xs text-emerald-800">Referencia informativa actual: Bs {money(autoReference)} / {units.find((unit) => unit.id === edit.referenceUnitId)?.symbol}</p> : null}</>}</td>
    <td className="border-r p-2">{isDraft && canManage ? <textarea form={formId} name="notes" maxLength={2000} value={edit.notes} onChange={(event) => setEdit({ ...edit, notes: event.target.value })} className="min-h-14 w-full rounded-md border px-2 py-1.5" aria-label={`Observaciones de ${row.productName}`} /> : row.notes || "—"}</td>
    <td className="border-r p-2">{isDraft && canManage ? <div className="space-y-1">
      <div className="flex gap-1"><input form={formId} name="effective_quantity" type="number" min="0.000001" step="any" value={edit.effectiveQuantity} onChange={(event) => setEdit({ ...edit, effectiveQuantity: event.target.value })} placeholder="Cantidad útil" className="w-28 min-w-0 rounded-md border px-2 py-1.5 text-right" aria-label={`Cantidad efectiva para ${row.productName}`} /><select form={formId} name="effective_unit_id" value={edit.effectiveUnitId} onChange={(event) => changeEffectiveUnit(event.target.value)} className="min-w-20 rounded-md border px-1" aria-label={`Unidad física efectiva de ${row.productName}`}>{compatibleUnits.map((unit) => <option key={unit.id} value={unit.id}>{unit.symbol}</option>)}</select></div>
      {row.documentedWeightValue != null ? <p className="text-xs text-slate-700">Peso documentado al crear: {row.documentedWeightValue} {row.documentedWeightUnitSymbol} ({row.documentedWeightKilograms} KG). No es otro saldo de inventario.</p> : null}
      <p className="text-xs text-slate-600">{edit.effectiveQuantity ? "Medido manualmente; no se reemplaza al cambiar el costo." : estimatedBaseQuantity !== null ? `Calculado por equivalencia: ${estimatedBaseQuantity} ${row.baseUnitSymbol}. Sin pesaje real; puedes confirmar o registrar una medición.` : "Falta medir; no existe equivalencia fija."} Solo unidades compatibles.</p>
      {normalizedEffective !== null ? <p className="text-xs">Costo físico previsto: Bs {money(total / normalizedEffective)} / {row.baseUnitSymbol}</p> : null}
    </div> : row.actualBaseQuantityRecorded || fixedQuantityKnown || (!isDraft && row.baseQuantity > 0) ? <>{row.baseQuantity} {row.baseUnitSymbol}{!row.actualBaseQuantityRecorded ? <p className="text-xs text-slate-600">{fixedQuantityKnown ? "Calculado por equivalencia; sin pesaje real." : "Cantidad histórica guardada; sin pesaje registrado."}</p> : null}{row.documentedWeightValue != null ? <p className="text-xs">Peso documentado original: {row.documentedWeightValue} {row.documentedWeightUnitSymbol} ({row.documentedWeightKilograms} KG)</p> : null}</> : <span className="text-xs text-amber-800">Falta medir cantidad efectiva</span>}</td>
    <td className="p-2 print:hidden">
      <form id={formId} onSubmit={onUpdate}><input type="hidden" name="product_id" value={row.productId}/><input type="hidden" name="receipt_date" value={row.date}/><input type="hidden" name="physical_commercial_label" value={edit.allowedUnitId===UNMEASURED_COMMERCIAL?edit.commercialLabel:purchaseOptions.find(o=>o.id===edit.allowedUnitId)?.label ?? row.unitLabel}/><input type="hidden" name="physical_inventory" value={row.physicalInventoryUnitId??""}/>
        <input type="hidden" name="id" value={row.id} />
        <input type="hidden" name="expected_updated_at" value={savedAt} />
        <input type="hidden" name="reference_price_origin" value={displayedReference === "" ? "" : edit.referenceOrigin} />
      </form>
      <span className="block text-xs font-medium">{isDraft ? "Borrador" : "Confirmado · protegido"}</span>
      {isDraft && canManage ? <div className="mt-1 flex flex-wrap gap-1">
        <button form={formId} type="submit" disabled={pending || !(changed || referenceChanged) || !edit.quantity || !edit.unitCost || ((edit.allowedUnitId === UNMEASURED_COMMERCIAL) && !edit.commercialLabel.trim())} className="rounded-md bg-emerald-800 px-2 py-1.5 text-xs text-white disabled:opacity-50">Guardar</button>
        <button type="button" disabled={!changed || pending} onClick={() => setEdit(initialEdit)} className="rounded-md border px-2 py-1.5 text-xs disabled:opacity-50">Descartar</button>
        <button type="button" disabled={pending} onClick={() => onAnnul(row.receiptId)} className="rounded-md border border-rose-300 px-2 py-1.5 text-xs text-rose-800">Anular borrador</button>
        {row.actualBaseQuantityRecorded || fixedQuantityKnown ? <button type="button" disabled={pending || changed || referenceChanged} onClick={() => onConfirm(row.receiptId)} className="rounded-md border border-emerald-800 px-2 py-1.5 text-xs text-emerald-900 disabled:opacity-50">Confirmar ingreso</button> : <span className="w-full text-xs text-amber-800">Mide la cantidad efectiva antes de confirmar.</span>}
      </div> : null}
      {!isDraft && canRectifyConfirmed ? <button type="button" onClick={() => setRectificationOpen((open) => !open)} aria-expanded={rectificationOpen} className="mt-1 rounded-md border border-amber-700 px-2 py-1.5 text-xs font-semibold text-amber-900 hover:bg-amber-50 print:hidden">{rectificationOpen ? "Cerrar rectificación" : "Rectificar con auditoría"}</button> : null}
    </td>
  </>;
  return <>
    <tr className="border-t align-top">{rowCells}</tr>
    {!isDraft && canRectifyConfirmed && rectificationOpen ? <tr className="border-t bg-amber-50/60 print:hidden"><td colSpan={showFinancialTotals ? 11 : 10} className="p-3">
      <ConfirmedPurchaseRectification row={row} products={products} units={units} allowedUnits={allowedUnits} presentations={presentations} onClose={() => setRectificationOpen(false)} onSuccess={onRectified} />
    </td></tr> : null}
  </>;
}

function ConfirmedPurchaseRectification({ row, products, units, allowedUnits, presentations, onClose, onSuccess }: {
  row: WarehousePurchase; products: Product[]; units: Unit[]; allowedUnits: AllowedUnit[];
  presentations: Presentation[]; onClose: () => void; onSuccess: (message: string) => void;
}) {
  const router = useRouter();
  const [pending, startTransition] = useTransition();
  const [message, setMessage] = useState<string | null>(null);
  const [productId, setProductId] = useState(row.productId);
  const [sourceQuantity, setSourceQuantity] = useState(String(row.quantity));
  const [unitCost, setUnitCost] = useState(String(row.unitPrice ?? 0));
  const [allowedUnitId, setAllowedUnitId] = useState(row.allowedUnitId ?? "");
  const [commercialLabel, setCommercialLabel] = useState(row.sourceKind === "commercial_unmeasured" ? row.unitLabel : "");
  const [effectiveQuantity, setEffectiveQuantity] = useState(row.actualBaseQuantityRecorded ? String(row.baseQuantity) : "");
  const [effectiveUnitId, setEffectiveUnitId] = useState(row.baseUnitId);
  const [referenceUnitId, setReferenceUnitId] = useState(row.referenceUnitId ?? "");
  const [referencePrice, setReferencePrice] = useState(row.referencePrice === null ? "" : String(row.referencePrice));
  const [referenceOrigin, setReferenceOrigin] = useState<"manual" | "calculated" | "">(row.referencePriceOrigin ?? "");
  const [notes, setNotes] = useState(row.notes);

  const product = products.find((item) => item.id === productId);
  const options = product ? getWarehousePurchaseUnits({
    productId, baseUnitId: product.baseUnitId, baseDimensionId: product.baseDimensionId,
    baseDimensionCode: product.baseDimensionCode, baseFactorToBase: product.baseFactorToBase,
    allowedUnits, units, presentations,
  }).filter((option) => option.allowedUnitId !== null).map((option) => {
    const unit = units.find((item) => item.id === option.unitId);
    const presentation = presentations.find((item) => item.id === option.presentationId);
    const unitName = allowedUnits.find((item) => item.id === option.allowedUnitId);
    const label = unit ? `${unit.name} (${unit.symbol})` : presentation ? `${presentation.name} (${presentation.symbol})` : unitName?.id ?? "Unidad configurada";
    return { id: option.allowedUnitId!, label };
  }) : [];
  const physicalUnits = product ? units.filter((unit) => unit.isActive && unit.dimensionId === product.baseDimensionId &&
    unit.factorToBase > 0 && Number.isFinite(unit.factorToBase) &&
    (product.baseDimensionCode !== "legacy_dump" || unit.id === product.baseUnitId)) : [];
  const referenceUnits = product ? units.filter((unit) => unit.isActive && unit.dimensionId === product.baseDimensionId) : [];
  const usesUnmeasuredPresentation = !allowedUnitId;

  function changeProduct(nextProductId: string) {
    const nextProduct = products.find((item) => item.id === nextProductId);
    const nextOptions = nextProduct ? getWarehousePurchaseUnits({
      productId: nextProductId, baseUnitId: nextProduct.baseUnitId, baseDimensionId: nextProduct.baseDimensionId,
      baseDimensionCode: nextProduct.baseDimensionCode, baseFactorToBase: nextProduct.baseFactorToBase,
      allowedUnits, units, presentations,
    }).filter((option) => option.allowedUnitId !== null) : [];
    const baseUnitId = nextProduct?.baseUnitId ?? "";
    setProductId(nextProductId);
    setAllowedUnitId(nextOptions[0]?.allowedUnitId ?? "");
    setCommercialLabel("");
    setEffectiveQuantity("");
    setEffectiveUnitId(baseUnitId);
    setReferenceUnitId("");
    setReferencePrice("");
    setReferenceOrigin("");
  }

  const rectificationAuto = effectiveQuantity.trim() || usesUnmeasuredPresentation
    ? measuredPurchaseReference(unitCost, sourceQuantity, effectiveQuantity, units.find((unit) => unit.id === effectiveUnitId), units.find((unit) => unit.id === referenceUnitId))
    : calculatedPurchaseReference(unitCost,
    purchaseReferenceSource(productId, allowedUnits.find((item) => item.id === allowedUnitId && item.productId === productId), units, presentations),
    units.find((item) => item.id === referenceUnitId));
  const rectificationReference = referenceOrigin === "calculated" ? rectificationAuto?.toString() ?? "" : referencePrice;
  function submit(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const form = new FormData(event.currentTarget);
    form.set("idempotency_key", crypto.randomUUID());
    startTransition(async () => {
      const result = await rectifyConfirmedWarehousePurchaseAction(form);
      if (!result.success) { setMessage(result.message); return; }
      onSuccess(result.message);
      router.refresh();
      onClose();
    });
  }

  return <form onSubmit={submit} className="rounded-xl border border-amber-300 bg-white p-4" aria-label={`Rectificación de ${row.productName}`}>
    <div className="flex flex-wrap items-start justify-between gap-3">
      <div><h3 className="font-semibold text-slate-950">Rectificación auditada de compra confirmada</h3>
        <p className="mt-1 max-w-4xl text-xs text-slate-700">Conserva los movimientos antiguos y registra su compensación. Solo procede si el lote sigue íntegro, sin consumos, conciliaciones ni recibos ligados. Compras con dependencias requieren un procedimiento compensatorio aparte.</p>
      </div><button type="button" onClick={onClose} className="rounded-md border px-2 py-1 text-xs">Cancelar</button>
    </div>
    <div className="mt-3 grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
      <label className="text-xs font-medium">Producto<select name="product_id" value={productId} onChange={(event) => changeProduct(event.target.value)} className="mt-1 w-full rounded-md border px-2 py-2">{products.filter((item) => item.hasPhysicalBase).map((item) => <option key={item.id} value={item.id}>{item.name}</option>)}</select></label>
      <label className="text-xs font-medium">Unidad comercial<select name="allowed_unit_id" value={allowedUnitId} onChange={(event) => setAllowedUnitId(event.target.value)} className="mt-1 w-full rounded-md border px-2 py-2"><option value="">Presentación sin equivalencia</option>{options.map((option) => <option key={option.id} value={option.id}>{option.label}</option>)}</select></label>
      {usesUnmeasuredPresentation ? <label className="text-xs font-medium">Etiqueta comercial<input name="commercial_label" required value={commercialLabel} onChange={(event) => setCommercialLabel(event.target.value)} maxLength={120} className="mt-1 w-full rounded-md border px-2 py-2" /></label> : <input type="hidden" name="commercial_label" value="" />}
      <label className="text-xs font-medium">Cantidad comercial<input name="source_quantity" type="number" min="0.000001" step="any" required value={sourceQuantity} onChange={(event) => setSourceQuantity(event.target.value)} className="mt-1 w-full rounded-md border px-2 py-2" /></label>
      <label className="text-xs font-medium">Costo unitario Bs<input name="unit_cost" type="number" min="0" step="any" required value={unitCost} onChange={(event) => setUnitCost(event.target.value)} className="mt-1 w-full rounded-md border px-2 py-2" /></label>
      <label className="text-xs font-medium">Cantidad física corregida<input name="effective_quantity" type="number" min="0.000001" step="any" required={usesUnmeasuredPresentation} value={effectiveQuantity} onChange={(event) => setEffectiveQuantity(event.target.value)} placeholder={usesUnmeasuredPresentation ? "Requerida" : "Usar equivalencia configurada"} className="mt-1 w-full rounded-md border px-2 py-2" /></label>
      <label className="text-xs font-medium">Unidad física<select value={effectiveUnitId} onChange={(event) => setEffectiveUnitId(event.target.value)} className="mt-1 w-full rounded-md border px-2 py-2"><option value="">Sin cantidad física manual</option>{physicalUnits.map((unit) => <option key={unit.id} value={unit.id}>{unit.name} ({unit.symbol})</option>)}</select><input type="hidden" name="effective_unit_id" value={effectiveQuantity ? effectiveUnitId : ""} /></label>
      <label className="text-xs font-medium">Unidad precio referencial<select name="reference_unit_id" value={referenceUnitId} onChange={(event) => setReferenceUnitId(event.target.value)} className="mt-1 w-full rounded-md border px-2 py-2"><option value="">Sin unidad</option>{referenceUnits.map((unit) => <option key={unit.id} value={unit.id}>{unit.name} ({unit.symbol})</option>)}</select></label>
      <label className="text-xs font-medium">Precio referencial<input name="reference_price" type="number" min="0" step="any" value={rectificationReference} onChange={(event) => { setReferencePrice(event.target.value); setReferenceOrigin("manual"); }} className="mt-1 w-full rounded-md border px-2 py-2" /></label>
      <label className="text-xs font-medium">Origen del precio<select value={referenceOrigin} onChange={(event) => setReferenceOrigin(event.target.value as "manual" | "calculated" | "")} className="mt-1 w-full rounded-md border px-2 py-2"><option value="">Sin precio</option><option value="manual">Manual</option><option value="calculated">Calculado automáticamente</option></select>{referenceOrigin === "calculated" && rectificationAuto === null ? <p>Falta equivalencia física fija o unidad compatible.</p> : null}</label>
      <label className="text-xs font-medium sm:col-span-2">Observaciones<textarea name="notes" maxLength={2000} value={notes} onChange={(event) => setNotes(event.target.value)} className="mt-1 w-full rounded-md border px-2 py-2" /></label>
      <label className="text-xs font-medium sm:col-span-2">Motivo obligatorio<textarea name="reason" minLength={8} maxLength={500} required placeholder="Explica por qué debe corregirse la compra" className="mt-1 w-full rounded-md border px-2 py-2" /></label>
    </div>
    <input type="hidden" name="id" value={row.id} />
    <input type="hidden" name="expected_updated_at" value={row.updatedAt} />
    <input type="hidden" name="reference_price_origin" value={rectificationReference !== "" ? referenceOrigin : ""} />
    <p className="mt-2 text-xs text-slate-600">Costo comercial estimado: Bs {(Number(sourceQuantity) * Number(unitCost)).toFixed(2)}. La corrección no cambia recibos emitidos y se bloquea si existen movimientos posteriores incompatibles.</p>
    {message ? <p role="alert" className="mt-2 rounded-md bg-rose-50 p-2 text-sm text-rose-900">{message}</p> : null}
    <button type="submit" disabled={pending} className="mt-3 rounded-md bg-amber-800 px-3 py-2 text-sm font-semibold text-white disabled:opacity-50">{pending ? "Guardando…" : "Confirmar rectificación auditada"}</button>
  </form>;
}
