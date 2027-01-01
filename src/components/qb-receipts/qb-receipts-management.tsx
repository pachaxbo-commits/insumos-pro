"use client";

import Link from "next/link";
import { useActionState, useMemo, useState } from "react";
import {
  Ban,
  CheckCircle2,
  ClipboardList,
  CircleDollarSign,
  FileText,
  History,
  ListChecks,
  Printer,
  ReceiptText,
  Save,
  Settings2,
} from "lucide-react";

import { Alert, AlertDescription, AlertTitle } from "@/components/ui/alert";
import { ReceiptLineWorkspace } from "@/components/qb-receipts/receipt-line-workspace";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Textarea } from "@/components/ui/textarea";
import {
  Tabs,
  TabsContent,
  TabsList,
  TabsTrigger,
} from "@/components/ui/tabs";
import {
  createQbReceiptDraftAction,
  emitQbReceiptAction,
  setQbReceiptManualTrackingAction,
  setQbReceiptPurchaseCostsAction,
  updateQbReceiptDraftAction,
  voidQbReceiptAction,
} from "@/lib/qb-receipts/actions";
import { formatBoliviaDate } from "@/lib/date-time";
import { summarizeReceiptTracking, summarizeReceipts } from "@/lib/qb-receipts/line-pricing";
import type {
  QbReceipt,
  QbReceiptActionState,
  QbReceiptComparisonUnit,
  QbReceiptCustomerGroup,
  QbReceiptLine,
  QbReceiptStatus,
} from "@/types/qb-receipts";
import type { UserRole } from "@/types/auth";

const initialState: QbReceiptActionState = { success: false };

const statusLabels: Record<QbReceiptStatus, string> = {
  borrador: "Borrador",
  emitido: "Emitido",
  anulado: "Anulado",
};

function money(value: number) {
  return new Intl.NumberFormat("es-BO", {
    style: "currency",
    currency: "BOB",
    maximumFractionDigits: 2,
  }).format(value);
}

function quantity(value: number) {
  return new Intl.NumberFormat("es-BO", { maximumFractionDigits: 3 }).format(
    value,
  );
}

function isCurrencyLikeUnit(symbol: string) {
  return ["BS", "BOB"].includes(symbol.trim().toUpperCase().replaceAll(".", ""));
}

function deliveredQuantityLabel(line: QbReceiptLine) {
  if (line.inputMode === "amount_bs") {
    return `Pedido por ${money(line.requestedAmountBs ?? line.fixedLineAmount ?? 0)}`;
  }

  if (isCurrencyLikeUnit(line.baseUnitSymbol)) {
    return `${quantity(line.deliveredBaseQuantity)} · unidad por corregir`;
  }

  return `${quantity(line.deliveredBaseQuantity)} ${line.baseUnitSymbol}`;
}

function statusClass(status: QbReceiptStatus) {
  if (status === "emitido")
    return "border-emerald-200 bg-emerald-50 text-emerald-700";
  if (status === "anulado")
    return "border-slate-200 bg-slate-50 text-slate-700";
  return "border-amber-200 bg-amber-50 text-amber-700";
}

function actionMessage(state: QbReceiptActionState) {
  if (!state.message) return null;

  return (
    <p
      className={`rounded-md p-3 text-sm ${state.success ? "bg-emerald-50 text-emerald-800" : "bg-destructive/5 text-destructive"}`}
    >
      {state.message}
      {state.receiptId ? (
        <Link className="ml-2 underline" href={`/recibos/${state.receiptId}`}>
          Ver recibo
        </Link>
      ) : null}
    </p>
  );
}

type LineDraft = {
  basePriceUsed: string;
  saveAsNewBasePrice: boolean;
  notes: string;
};

function buildLineDraft(line: QbReceiptLine): LineDraft {
  return {
    basePriceUsed:
      line.basePriceUsed === null ? "" : String(line.basePriceUsed),
    saveAsNewBasePrice:
      line.currentBasePrice === null && line.saveAsNewBasePrice,
    notes: line.notes ?? "",
  };
}

function getDraftPriceState(value: string): "pending" | "invalid" | "valid" {
  if (!value.trim()) return "pending";
  const parsed = Number(value);
  return Number.isFinite(parsed) && parsed > 0 && parsed <= 99999999
    ? "valid"
    : "invalid";
}

function pricesMatch(left: number | null, right: string) {
  if (left === null || getDraftPriceState(right) !== "valid") return false;
  return Math.abs(left - Number(right)) < 0.000001;
}

function hasAtMostTwoDecimals(value: string) {
  if (getDraftPriceState(value) !== "valid") return false;
  const price = Number(value);
  return Math.abs(price * 100 - Math.round(price * 100)) < 0.00000001;
}

function ReceiptFactorInput({
  receiptId,
  label,
  name,
  defaultValue,
}: {
  receiptId: string;
  label: string;
  name:
    | "distance_factor_percent"
    | "exigency_factor_percent"
    | "weather_factor_percent"
    | "extraordinary_factor_percent";
  defaultValue: number;
}) {
  const inputId = `${name}-${receiptId}`;

  return (
    <div className="space-y-2">
      <Label htmlFor={inputId}>{label}</Label>
      <div className="relative">
        <Input
          id={inputId}
          name={name}
          type="number"
          inputMode="decimal"
          min="0"
          max="1000"
          step="1"
          defaultValue={defaultValue}
          required
          className="pr-9"
        />
        <span className="pointer-events-none absolute inset-y-0 right-3 flex items-center text-sm text-muted-foreground">
          %
        </span>
      </div>
    </div>
  );
}

function CreateReceiptPanel({
  groups,
  action,
  pending,
}: {
  groups: QbReceiptCustomerGroup[];
  action: (formData: FormData) => void;
  pending: boolean;
}) {
  const [customerId, setCustomerId] = useState(groups[0]?.customerId ?? "");
  const [selectedOrders, setSelectedOrders] = useState<string[]>([]);
  const selectedGroup =
    groups.find((group) => group.customerId === customerId) ?? null;

  function toggleOrder(orderId: string) {
    setSelectedOrders((current) =>
      current.includes(orderId)
        ? current.filter((id) => id !== orderId)
        : [...current, orderId],
    );
  }

  return (
    <Card>
      <CardHeader>
        <CardTitle className="flex items-center gap-2 text-base">
          <ReceiptText className="size-4 text-emerald-700" />
          Nuevo recibo acumulativo
        </CardTitle>
      </CardHeader>
      <CardContent>
        {!groups.length ? (
          <div className="space-y-3 rounded-lg border border-sky-200 bg-sky-50 p-4 text-sm text-sky-950">
            <p className="font-semibold">Todavía no hay entregas listas para generar recibo.</p>
            <ol className="list-decimal space-y-1 pl-5 text-sky-900">
              <li>Inventario completa y finaliza la preparación.</li>
              <li>El entregador registra las cantidades reales y confirma la entrega.</li>
              <li>El pedido aparecerá aquí, en “Por crear”.</li>
            </ol>
            <Button asChild variant="outline" className="bg-white">
              <Link href="/matriz-operativa">Abrir preparación y entregas</Link>
            </Button>
          </div>
        ) : (
          <form action={action} className="space-y-4">
            <p className="rounded-md border border-sky-200 bg-sky-50 p-3 text-sm text-sky-900">
              El recibo incluirá únicamente las cantidades reales confirmadas
              por el entregador.
            </p>
            <input type="hidden" name="customer_id" value={customerId} />
            <input
              type="hidden"
              name="order_ids"
              value={JSON.stringify(selectedOrders)}
            />

            <div className="space-y-2">
              <Label>Cliente</Label>
              <Select
                value={customerId}
                onValueChange={(value) => {
                  setCustomerId(value);
                  setSelectedOrders([]);
                }}
              >
                <SelectTrigger className="w-full">
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  {groups.map((group) => (
                    <SelectItem key={group.customerId} value={group.customerId}>
                      {group.customerName}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>

            <div className="space-y-2">
              <div className="flex flex-wrap items-center justify-between gap-2">
                <Label>Pedidos entregados</Label>
                <Button
                  type="button"
                  size="sm"
                  variant="outline"
                  onClick={() => {
                    const orderIds = (selectedGroup?.orders ?? []).map(
                      (order) => order.id,
                    );
                    setSelectedOrders(
                      selectedOrders.length === orderIds.length ? [] : orderIds,
                    );
                  }}
                >
                  {selectedOrders.length ===
                  (selectedGroup?.orders.length ?? 0)
                    ? "Quitar selección"
                    : "Seleccionar todos"}
                </Button>
              </div>
              <div className="space-y-2">
                {(selectedGroup?.orders ?? []).map((order) => (
                  <label
                    key={order.id}
                    className="flex items-start gap-3 rounded-md border p-3 text-sm"
                  >
                    <input
                      type="checkbox"
                      checked={selectedOrders.includes(order.id)}
                      onChange={() => toggleOrder(order.id)}
                      className="mt-1 size-4"
                    />
                    <span className="min-w-0">
                      <span className="block font-mono font-medium">
                        {order.reference}
                      </span>
                      <span className="block text-muted-foreground">
                        {formatBoliviaDate(order.deliveredAt, "short")} ·{" "}
                        {order.deliveredLineCount} lineas entregadas
                      </span>
                      {order.locationLabel ? (
                        <span className="block text-muted-foreground">
                          {order.locationLabel}
                        </span>
                      ) : null}
                    </span>
                  </label>
                ))}
              </div>
            </div>

            <Button
              type="submit"
              disabled={pending || selectedOrders.length === 0}
            >
              <FileText className="size-4" />
              {pending ? "Generando..." : "Generar recibo acumulativo"}
            </Button>
          </form>
        )}
      </CardContent>
    </Card>
  );
}

type PurchaseCostDraft = {
  purchaseCostTotal: string;
  referenceUnitId: string;
  referenceValue: string;
};

function buildPurchaseCostDraft(line: QbReceiptLine): PurchaseCostDraft {
  return {
    purchaseCostTotal:
      line.purchaseCostTotal === null ? "" : String(line.purchaseCostTotal),
    referenceUnitId: line.purchaseCostReferenceUnitId ?? "",
    referenceValue:
      line.purchaseCostReferenceValue === null
        ? ""
        : String(line.purchaseCostReferenceValue),
  };
}

function validOptionalCost(value: string) {
  if (!value.trim()) return true;
  const parsed = Number(value);
  return Number.isFinite(parsed) && parsed >= 0;
}

function PurchaseCostEditor({
  receipt,
  comparisonUnits,
}: {
  receipt: QbReceipt;
  comparisonUnits: QbReceiptComparisonUnit[];
}) {
  const [state, action, pending] = useActionState(
    setQbReceiptPurchaseCostsAction,
    initialState,
  );
  const [lines, setLines] = useState<Record<string, PurchaseCostDraft>>(() =>
    Object.fromEntries(
      receipt.lines.map((line) => [line.id, buildPurchaseCostDraft(line)]),
    ),
  );
  const payload = useMemo(
    () =>
      JSON.stringify(
        receipt.lines.map((line) => {
          const draft = lines[line.id] ?? buildPurchaseCostDraft(line);
          return {
            lineId: line.id,
            purchaseCostTotal: draft.purchaseCostTotal,
            referenceUnitId: draft.referenceUnitId,
            referenceValue: draft.referenceValue,
          };
        }),
      ),
    [lines, receipt.lines],
  );
  const invalid = receipt.lines.some((line) => {
    const draft = lines[line.id] ?? buildPurchaseCostDraft(line);
    return (
      !validOptionalCost(draft.purchaseCostTotal) ||
      !validOptionalCost(draft.referenceValue) ||
      (Boolean(draft.referenceUnitId) !== Boolean(draft.referenceValue.trim()))
    );
  });

  function updateLine(lineId: string, patch: Partial<PurchaseCostDraft>) {
    setLines((current) => ({
      ...current,
      [lineId]: {
        ...(current[lineId] ??
          buildPurchaseCostDraft(
            receipt.lines.find((line) => line.id === lineId)!,
          )),
        ...patch,
      },
    }));
  }

  return (
    <div className="space-y-3 rounded-lg border-2 border-indigo-300 bg-indigo-50/40 p-3">
      <div>
        <p className="font-semibold text-indigo-950">
          Tabla solicitada · Costos de compra y utilidad
        </p>
        <p className="text-sm text-indigo-900/75">
          Solo administración. Nunca aparece en el recibo del cliente. Elige la
          unidad usada en esa compra y escribe el valor calculado con el peso real
          de bodega; esto no modifica el pedido ni el precio de venta.
        </p>
      </div>
      {actionMessage(state)}
      {invalid ? (
        <p className="rounded-md bg-amber-50 p-2 text-sm text-amber-800">
          Revisa los importes. La unidad comparativa y su costo deben completarse juntos.
        </p>
      ) : null}
      <form action={action} className="space-y-3">
        <input type="hidden" name="receipt_id" value={receipt.id} />
        <input type="hidden" name="lines" value={payload} />
        <div className="overflow-x-auto rounded-md border bg-background">
          <table className="w-full min-w-[980px] text-sm">
            <thead className="bg-muted/60 text-left text-xs text-muted-foreground">
              <tr>
                <th className="px-3 py-2">Producto</th>
                <th className="px-3 py-2 text-right">Importe vendido</th>
                <th className="px-3 py-2">Costo total compra</th>
                <th className="px-3 py-2">Unidad comparación</th>
                <th className="px-3 py-2">Costo por unidad</th>
                <th className="px-3 py-2">Último costo compra</th>
                <th className="px-3 py-2 text-right">Utilidad</th>
              </tr>
            </thead>
            <tbody className="divide-y">
              {receipt.lines.map((line) => {
                const draft = lines[line.id] ?? buildPurchaseCostDraft(line);
                const cost = draft.purchaseCostTotal.trim()
                  ? Number(draft.purchaseCostTotal)
                  : null;
                const profit =
                  cost !== null && Number.isFinite(cost) && line.lineTotal !== null
                    ? line.lineTotal - cost
                    : null;
                return (
                  <tr key={line.id}>
                    <td className="px-3 py-3">
                      <p className="font-medium">{line.productName}</p>
                      <p className="text-xs text-muted-foreground">
                        {quantity(line.deliveredBaseQuantity)} {line.baseUnitSymbol}
                      </p>
                    </td>
                    <td className="px-3 py-3 text-right font-medium">
                      {line.lineTotal === null ? "Pendiente" : money(line.lineTotal)}
                    </td>
                    <td className="px-3 py-3">
                      <Input
                        aria-label={`Costo total de compra para ${line.productName}`}
                        type="number"
                        min="0"
                        step="0.01"
                        placeholder="Bs 0,00"
                        value={draft.purchaseCostTotal}
                        onChange={(event) =>
                          updateLine(line.id, {
                            purchaseCostTotal: event.target.value,
                          })
                        }
                      />
                    </td>
                    <td className="px-3 py-3">
                      <Select
                        value={draft.referenceUnitId || "none"}
                        onValueChange={(value) =>
                          updateLine(
                            line.id,
                            value === "none"
                              ? { referenceUnitId: "", referenceValue: "" }
                              : { referenceUnitId: value },
                          )
                        }
                      >
                        <SelectTrigger aria-label={`Unidad de comparación para ${line.productName}`}>
                          <SelectValue placeholder="Elegir unidad" />
                        </SelectTrigger>
                        <SelectContent>
                          <SelectItem value="none">Sin comparación</SelectItem>
                          {comparisonUnits.map((unit) => (
                            <SelectItem key={unit.id} value={unit.id}>
                              {unit.name} ({unit.symbol})
                            </SelectItem>
                          ))}
                        </SelectContent>
                      </Select>
                    </td>
                    <td className="px-3 py-3">
                      <Input
                        aria-label={`Costo comparativo para ${line.productName}`}
                        type="number"
                        min="0"
                        step="0.0001"
                        placeholder="Bs 0,00"
                        disabled={!draft.referenceUnitId}
                        value={draft.referenceValue}
                        onChange={(event) =>
                          updateLine(line.id, {
                            referenceValue: event.target.value,
                          })
                        }
                      />
                    </td>
                    <td className="px-3 py-3 text-xs">
                      {line.previousPurchaseCostReferenceValue === null ? (
                        <span className="text-muted-foreground">Sin anterior</span>
                      ) : (
                        <>
                          <p className="font-medium">
                            {money(line.previousPurchaseCostReferenceValue)}
                          </p>
                          <p className="text-muted-foreground">
                            por {line.previousPurchaseCostReferenceUnitSymbol}
                          </p>
                        </>
                      )}
                    </td>
                    <td className={`px-3 py-3 text-right font-semibold ${profit !== null && profit < 0 ? "text-red-700" : "text-emerald-700"}`}>
                      {profit === null ? "Costo pendiente" : money(profit)}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
        <Button type="submit" variant="outline" disabled={pending || invalid}>
          <Save className="size-4" />
          {pending ? "Guardando costos..." : "Guardar costos de compra"}
        </Button>
      </form>
    </div>
  );
}

function DraftEditor({
  receipt,
  updateAction,
  updatePending,
  emitAction,
  emitPending,
  voidAction,
  voidPending,
  comparisonUnits,
  isSupervisor = false,
}: {
  receipt: QbReceipt;
  updateAction: (formData: FormData) => void;
  updatePending: boolean;
  emitAction: (formData: FormData) => void;
  emitPending: boolean;
  voidAction: (formData: FormData) => void;
  voidPending: boolean;
  comparisonUnits: QbReceiptComparisonUnit[];
  isSupervisor?: boolean;
}) {
  const [draftStep, setDraftStep] = useState("venta");
  const [lines, setLines] = useState<Record<string, LineDraft>>(() =>
    Object.fromEntries(
      receipt.lines.map((line) => [line.id, buildLineDraft(line)]),
    ),
  );
  const linesPayload = useMemo(
    () =>
      JSON.stringify(
        receipt.lines.map((line) => {
          const draft = lines[line.id] ?? buildLineDraft(line);
          return {
            lineId: line.id,
            basePriceUsed: draft.basePriceUsed,
            expectedBasePrice: line.currentBasePrice,
            saveAsNewBasePrice:
              line.inputMode === "quantity" &&
              draft.saveAsNewBasePrice &&
              !pricesMatch(line.currentBasePrice, draft.basePriceUsed),
            notes: draft.notes,
          };
        }),
      ),
    [lines, receipt.lines],
  );
  const hasPendingDraftLines = receipt.lines.some(
    (line) =>
      getDraftPriceState(
        (lines[line.id] ?? buildLineDraft(line)).basePriceUsed,
      ) === "pending",
  );
  const hasInvalidDraftLines = receipt.lines.some(
    (line) =>
      getDraftPriceState(
        (lines[line.id] ?? buildLineDraft(line)).basePriceUsed,
      ) === "invalid",
  );
  const hasInvalidBasePriceUpdates = receipt.lines.some((line) => {
    const draft = lines[line.id] ?? buildLineDraft(line);
    return (
      draft.saveAsNewBasePrice &&
      !pricesMatch(line.currentBasePrice, draft.basePriceUsed) &&
      !hasAtMostTwoDecimals(draft.basePriceUsed)
    );
  });
  const linesWithInvalidPhysicalUnit = receipt.lines.filter(
    (line) =>
      line.inputMode === "quantity" &&
      isCurrencyLikeUnit(line.baseUnitSymbol),
  );
  const canEmit =
    !receipt.hasPendingPrices &&
    !hasPendingDraftLines &&
    !hasInvalidDraftLines &&
    linesWithInvalidPhysicalUnit.length === 0 &&
    receipt.lines.length > 0 &&
    receipt.subtotalAmount > 0 &&
    receipt.totalAmount > 0;

  function updateLine(lineId: string, patch: Partial<LineDraft>) {
    setLines((current) => ({
      ...current,
      [lineId]: {
        ...(current[lineId] ??
          buildLineDraft(receipt.lines.find((line) => line.id === lineId)!)),
        ...patch,
      },
    }));
  }

  return (
    <div className="space-y-4">

      {receipt.hasPendingPrices ||
      hasPendingDraftLines ||
      hasInvalidDraftLines ||
      hasInvalidBasePriceUpdates ? (
        <Alert>
          <AlertTitle>
            {hasInvalidDraftLines || hasInvalidBasePriceUpdates
              ? "Revisa los precios"
              : "Precios pendientes"}
          </AlertTitle>
          <AlertDescription>
            {hasInvalidDraftLines
              ? "Cada precio escrito debe ser un número positivo válido."
              : hasInvalidBasePriceUpdates
                ? "Un precio que se guardará como precio base debe tener como máximo dos decimales."
                : "Puedes guardar el borrador con precios pendientes y completarlos posteriormente."}
          </AlertDescription>
        </Alert>
      ) : null}
      {linesWithInvalidPhysicalUnit.length ? (
        <Alert variant="destructive">
          <AlertTitle>No es un error de precio: falta definir la unidad</AlertTitle>
          <AlertDescription className="space-y-3">
            <p>
              En el pedido de {linesWithInvalidPhysicalUnit.map((line) => line.productName).join(", ")}
              {" "}se guardó “BS” como si fuera una cantidad. “BS” significa bolivianos; el sistema
              no puede adivinar si 0,5 corresponde a kg, libra, unidad u otra medida.
            </p>
            <ol className="list-decimal space-y-1 pl-5">
              <li>Abre cada producto y elige su unidad física correcta.</li>
              <li>Regresa y anula este borrador.</li>
              <li>Créalo nuevamente para que tome la unidad corregida.</li>
            </ol>
            <div className="flex flex-wrap gap-2">
              {linesWithInvalidPhysicalUnit.map((line) => (
                <Button key={line.id} asChild size="sm" variant="outline">
                  <Link href={`/productos?q=${encodeURIComponent(line.productName)}`}>
                    Corregir {line.productName}
                  </Link>
                </Button>
              ))}
              <form action={voidAction}>
                <input type="hidden" name="receipt_id" value={receipt.id} />
                <input
                  type="hidden"
                  name="reason"
                  value="Regenerar después de corregir la unidad de cantidad"
                />
                <Button type="submit" size="sm" variant="outline" disabled={voidPending}>
                  <Ban className="size-4" />
                  {voidPending ? "Anulando..." : "Después de corregir: anular borrador"}
                </Button>
              </form>
            </div>
          </AlertDescription>
        </Alert>
      ) : null}

      <Tabs value={draftStep} onValueChange={setDraftStep} className="space-y-4">
        <TabsList className="group-data-horizontal/tabs:h-auto h-auto w-full flex-wrap justify-start rounded-xl bg-muted/70 p-1">
          <TabsTrigger value="venta" className="min-h-10 flex-none px-4">
            <CircleDollarSign className="size-4" />
            1. Precios de venta
          </TabsTrigger>
          {!isSupervisor ? <TabsTrigger value="costos" className="min-h-10 flex-none px-4">
            <ClipboardList className="size-4" />
            2. Costos y utilidad
          </TabsTrigger> : null}
          <TabsTrigger value="emitir" className="min-h-10 flex-none px-4">
            <CheckCircle2 className="size-4" />
            3. Revisar y emitir
          </TabsTrigger>
        </TabsList>

        <TabsContent value="venta">
          <form action={updateAction} className="space-y-4 rounded-xl border bg-muted/15 p-4">
            <input type="hidden" name="receipt_id" value={receipt.id} />
            <input type="hidden" name="lines" value={linesPayload} />
            {isSupervisor ? <>
              <input type="hidden" name="distance_factor_percent" value="0" />
              <input type="hidden" name="exigency_factor_percent" value="0" />
              <input type="hidden" name="weather_factor_percent" value="0" />
              <input type="hidden" name="extraordinary_factor_percent" value="0" />
            </> : null}

            {!isSupervisor ? <section className="rounded-lg border bg-background p-3">
              <div className="flex items-center gap-2 font-medium">
                <Settings2 className="size-4" />
                Ajustes porcentuales del recibo (opcional)
              </div>
              <p className="mt-1 text-sm text-muted-foreground">
                Se suman y se aplican a todo el recibo, no a productos individuales.
              </p>
              <div className="mt-3 grid gap-3 md:grid-cols-4">
                <ReceiptFactorInput receiptId={receipt.id} label="Distancia" name="distance_factor_percent" defaultValue={receipt.distanceFactorPercent} />
                <ReceiptFactorInput receiptId={receipt.id} label="Exigencia" name="exigency_factor_percent" defaultValue={receipt.exigencyFactorPercent} />
                <ReceiptFactorInput receiptId={receipt.id} label="Clima" name="weather_factor_percent" defaultValue={receipt.weatherFactorPercent} />
                <ReceiptFactorInput receiptId={receipt.id} label="Extraordinario" name="extraordinary_factor_percent" defaultValue={receipt.extraordinaryFactorPercent} />
              </div>
            </section> : <p className="rounded-lg border bg-background p-3 text-sm text-muted-foreground">Los ajustes internos se conservan. Puedes actualizar el precio de venta de este recibo sin cambiar precios maestros.</p>}

            <div>
              <h3 className="font-semibold">Define cuánto se cobrará</h3>
              <p className="text-sm text-muted-foreground">
                La cantidad ya viene de la entrega. Escribe únicamente el precio de venta por unidad.
              </p>
            </div>

            <div className="overflow-hidden rounded-lg border bg-background">
              <div className="hidden grid-cols-[minmax(0,1.4fr)_170px_190px_130px] gap-4 border-b bg-muted/50 px-4 py-3 text-xs font-medium text-muted-foreground md:grid">
                <span>Producto</span>
                <span>Cantidad real</span>
                <span>Precio de venta</span>
                <span className="text-right">Total</span>
              </div>
              <div className="divide-y">
                {receipt.lines.map((line) => {
                  const draft = lines[line.id] ?? buildLineDraft(line);
                  const priceState = getDraftPriceState(draft.basePriceUsed);
                  const matchesCurrentPrice = pricesMatch(line.currentBasePrice, draft.basePriceUsed);
                  const savedPriceMatchesDraft =
                    line.basePriceUsed !== null && pricesMatch(line.basePriceUsed, draft.basePriceUsed);
                  const totalLabel =
                    line.inputMode === "amount_bs"
                      ? money(line.fixedLineAmount ?? 0)
                      : priceState === "invalid"
                        ? "Precio inválido"
                        : priceState === "pending"
                          ? "Precio pendiente"
                          : savedPriceMatchesDraft && line.lineTotal !== null && line.lineTotal > 0
                            ? money(line.lineTotal)
                            : "Se calcula al guardar";

                  return (
                    <div key={line.id} className="grid gap-3 px-4 py-4 md:grid-cols-[minmax(0,1.4fr)_170px_190px_130px] md:items-start">
                      <div className="min-w-0">
                        <p className="font-medium">{line.productName}</p>
                      </div>
                      <div>
                        <p className="text-xs font-medium text-muted-foreground md:hidden">Cantidad real</p>
                        <p className={isCurrencyLikeUnit(line.baseUnitSymbol) ? "font-medium text-red-700" : "text-muted-foreground"}>
                          {deliveredQuantityLabel(line)}
                        </p>
                      </div>
                      <div className="space-y-1">
                        <p className="text-xs font-medium text-muted-foreground md:hidden">Precio de venta</p>
                        {line.inputMode === "quantity" && isCurrencyLikeUnit(line.baseUnitSymbol) ? (
                          <div className="rounded-md border border-red-200 bg-red-50 px-3 py-2 text-xs font-medium text-red-700">
                            Primero corrige la unidad del producto.
                          </div>
                        ) : line.inputMode === "amount_bs" ? (
                          <div className="rounded-md border bg-muted/30 px-3 py-2">
                            <p className="font-medium">Importe fijo</p>
                            <p className="text-xs text-muted-foreground">{money(line.requestedAmountBs ?? 0)}</p>
                            <p className="text-xs text-muted-foreground">Importe fijo; la cantidad real solo afecta inventario.</p>
                            <p className="text-xs text-muted-foreground">El precio y el importe quedan conservados por snapshot.</p>
                          </div>
                        ) : (
                          <Input
                            aria-label={`Precio aplicado para ${line.productName}`}
                            type="number"
                            min="0.5"
                            step="0.5"
                            placeholder="Ej. 25"
                            value={draft.basePriceUsed}
                            onChange={(event) => {
                              const basePriceUsed = event.target.value;
                              const wasValid = getDraftPriceState(draft.basePriceUsed) === "valid";
                              const isValid = getDraftPriceState(basePriceUsed) === "valid";
                              updateLine(line.id, {
                                basePriceUsed,
                                  ...(!isSupervisor && isValid
                                  ? line.currentBasePrice === null && !wasValid
                                    ? { saveAsNewBasePrice: true }
                                    : {}
                                  : { saveAsNewBasePrice: false }),
                              });
                            }}
                          />
                        )}
                        {line.inputMode === "quantity" ? (
                          <p className="text-xs text-muted-foreground">Bs por {line.currentBasePriceUnitSymbol ?? line.baseUnitSymbol}</p>
                        ) : null}
                      </div>
                      <div className="md:text-right">
                        <p className="text-xs font-medium text-muted-foreground md:hidden">Total</p>
                        <p className="font-semibold">{totalLabel}</p>
                      </div>
                      {!isSupervisor ? <details className="text-xs text-muted-foreground md:col-span-4">
                        <summary className="cursor-pointer select-none font-medium text-slate-600">
                          Ver precio anterior y opciones avanzadas
                        </summary>
                        <div className="mt-3 grid gap-3 rounded-lg bg-muted/35 p-3 sm:grid-cols-2 lg:grid-cols-3">
                          <div>
                            <p className="font-medium text-foreground">Precio actual del producto</p>
                            <p>{line.currentBasePrice === null ? "Este producto todavía no tiene precio base." : `${money(line.currentBasePrice)} por ${line.currentBasePriceUnitSymbol ?? line.baseUnitSymbol}`}</p>
                          </div>
                          <div>
                            <p className="font-medium text-foreground">Precio base equivalente</p>
                            <p>{line.salePricePerArroba !== null ? `${money(line.salePricePerArroba)} por arroba` : line.basePricePerArroba !== null ? `${money(line.basePricePerArroba)} por arroba` : "No se usa para este producto"}</p>
                          </div>
                          <div>
                            <p className="font-medium text-foreground">Precio base anterior</p>
                            <p>{line.previousSalePricePerArroba !== null ? `${money(line.previousSalePricePerArroba)} por arroba` : line.previousSalePrice !== null ? money(line.previousSalePrice) : line.previousBasePrice !== null ? money(line.previousBasePrice) : "Sin precio anterior"}</p>
                          </div>
                          {line.inputMode === "quantity" && matchesCurrentPrice ? (
                            <p className="font-medium text-emerald-700 sm:col-span-2 lg:col-span-3">
                              El precio aplicado ya coincide con el precio base.
                            </p>
                          ) : null}
                          {line.inputMode === "quantity" && !matchesCurrentPrice ? (
                            <label className="flex items-start gap-2 sm:col-span-2 lg:col-span-3">
                              <input
                                type="checkbox"
                                checked={draft.saveAsNewBasePrice}
                                disabled={priceState !== "valid"}
                                onChange={(event) => updateLine(line.id, { saveAsNewBasePrice: event.target.checked })}
                                className="mt-0.5 size-4"
                              />
                              <span>Guardar este precio como precio base para próximos pedidos.</span>
                            </label>
                          ) : null}
                          {line.inputMode === "quantity" && !matchesCurrentPrice && priceState === "valid" ? (
                            <p className={draft.saveAsNewBasePrice ? "font-medium text-amber-700 sm:col-span-2 lg:col-span-3" : "sm:col-span-2 lg:col-span-3"}>
                              {draft.saveAsNewBasePrice && line.currentBasePrice !== null
                                ? `Confirmas reemplazar ${money(line.currentBasePrice)} por ${money(Number(draft.basePriceUsed))}.`
                                : "Precio excepcional: se usará solo en este recibo."}
                            </p>
                          ) : null}
                          <div className="space-y-1 sm:col-span-2 lg:col-span-3">
                            <Label htmlFor={`line-note-${line.id}`} className="text-xs">Nota interna de esta línea</Label>
                            <Input
                              id={`line-note-${line.id}`}
                              value={draft.notes}
                              onChange={(event) => updateLine(line.id, { notes: event.target.value })}
                              placeholder="Opcional"
                            />
                          </div>
                          <p className="font-mono text-[11px] sm:col-span-2 lg:col-span-3">Pedido: {line.orderReference}</p>
                        </div>
                      </details> : null}
                    </div>
                  );
                })}
              </div>
            </div>

            <section className="rounded-lg border bg-background p-3">
              <p className="font-medium">Notas del recibo (opcional)</p>
              <div className="mt-3 grid gap-3 md:grid-cols-2">
                <div className="space-y-2">
                  <Label>Nota visible para el cliente</Label>
                  <Textarea name="visible_note" defaultValue={receipt.visibleNote ?? ""} rows={2} />
                  <p className="text-xs text-muted-foreground">Aparece en el documento que se entrega al cliente.</p>
                </div>
                <div className="space-y-2">
                  <Label>Nota interna</Label>
                  {!isSupervisor ? <Textarea name="internal_notes" defaultValue={receipt.internalNotes ?? ""} rows={2} /> : <input type="hidden" name="internal_notes" value="" />}
                  <p className="text-xs text-muted-foreground">Solo la ve administración.</p>
                </div>
              </div>
            </section>

            <div className="sticky bottom-3 z-10 flex flex-wrap items-center justify-between gap-3 rounded-xl border bg-background/95 p-3 shadow-lg backdrop-blur">
              <p className="text-sm text-muted-foreground">
                {linesWithInvalidPhysicalUnit.length
                  ? "Corrige las unidades y regenera el borrador antes de continuar."
                  : "Guarda antes de pasar a costos o emitir."}
              </p>
              <Button type="submit" disabled={updatePending || hasInvalidDraftLines || hasInvalidBasePriceUpdates || linesWithInvalidPhysicalUnit.length > 0}>
                <Save className="size-4" />
                {updatePending ? "Guardando..." : "Guardar precios"}
              </Button>
            </div>
          </form>
        </TabsContent>

        {!isSupervisor ? <TabsContent value="costos">
          <PurchaseCostEditor receipt={receipt} comparisonUnits={comparisonUnits} />
        </TabsContent> : null}

        <TabsContent value="emitir">
          <div className="space-y-4 rounded-xl border bg-muted/15 p-4">
            <div>
              <h3 className="font-semibold">Revisión final</h3>
              <p className="text-sm text-muted-foreground">Comprueba el documento antes de dejarlo cerrado.</p>
            </div>
            <div className="grid gap-3 sm:grid-cols-3">
              <div className="rounded-lg border bg-background p-3">
                <p className="text-xs text-muted-foreground">Productos</p>
                <p className="text-xl font-semibold">{receipt.lines.length}</p>
              </div>
              <div className="rounded-lg border bg-background p-3">
                <p className="text-xs text-muted-foreground">Estado de precios</p>
                <p className="font-semibold">{receipt.hasPendingPrices ? "Faltan precios" : "Completo"}</p>
              </div>
              <div className="rounded-lg border bg-background p-3">
                <p className="text-xs text-muted-foreground">Total del recibo</p>
                <p className="text-xl font-semibold">{receipt.hasPendingPrices ? "Pendiente" : money(receipt.totalAmount)}</p>
              </div>
            </div>
            <Button asChild variant="outline">
              <Link href={`/recibos/${receipt.id}`}>
                <Printer className="size-4" />
                Abrir vista previa
              </Link>
            </Button>
            <div className="flex flex-wrap items-center gap-3 border-t pt-4">
              <form action={emitAction}>
                <input type="hidden" name="receipt_id" value={receipt.id} />
                <Button type="submit" disabled={emitPending || !canEmit}>
                  <CheckCircle2 className="size-4" />
                  {emitPending ? "Emitiendo..." : "Emitir recibo"}
                </Button>
              </form>
              {!canEmit ? (
                <p className="text-sm text-muted-foreground">Guarda precios válidos y verifica que el total sea positivo.</p>
              ) : (
                <p className="text-sm text-emerald-700">El recibo está listo para emitirse.</p>
              )}
            </div>
            <details className="border-t pt-3">
              <summary className="cursor-pointer text-sm text-muted-foreground">Opciones del borrador</summary>
              <form action={voidAction} className="mt-3 flex flex-wrap gap-2">
                <input type="hidden" name="receipt_id" value={receipt.id} />
                <Input name="reason" placeholder="Motivo opcional" className="h-9 w-60" />
                <Button type="submit" variant="outline" disabled={voidPending}>
                  <Ban className="size-4" />
                  Anular borrador
                </Button>
              </form>
            </details>
          </div>
        </TabsContent>
      </Tabs>
    </div>
  );
}

function ReceiptCard({
  receipt,
  relatedReceipts,
  comparisonUnits,
  updateAction,
  updatePending,
  emitAction,
  emitPending,
  voidAction,
  voidPending,
  isSupervisor = false,
}: {
  receipt: QbReceipt;
  relatedReceipts: QbReceipt[];
  hideMonthlySummary?: boolean;
  comparisonUnits: QbReceiptComparisonUnit[];
  updateAction: (formData: FormData) => void;
  updatePending: boolean;
  emitAction: (formData: FormData) => void;
  emitPending: boolean;
  voidAction: (formData: FormData) => void;
  voidPending: boolean;
  isSupervisor?: boolean;
}) {
  const [trackingState, trackingAction, trackingPending] = useActionState(
    setQbReceiptManualTrackingAction,
    initialState,
  );

  return (
    <Card id={`receipt-${receipt.id}`} className="scroll-mt-24">
      <CardHeader className="gap-3 sm:flex-row sm:items-start sm:justify-between">
        <div>
          <CardTitle className="font-mono text-base">
            {receipt.number}
          </CardTitle>
          <p className="mt-1 text-sm text-muted-foreground">
            {receipt.customerName}
          </p>
          <p className="mt-2 text-base font-semibold text-slate-900">
            {formatBoliviaDate(receipt.periodStart, "short")} -{" "}
            {formatBoliviaDate(receipt.periodEnd, "short")}
          </p>
          <p className="text-xs text-muted-foreground">Periodo del recibo</p>
        </div>
        <div className="flex flex-wrap items-center gap-2">
          <Badge
            variant="outline"
            className={`rounded-full ${statusClass(receipt.status)}`}
          >
            {statusLabels[receipt.status]}
          </Badge>
          <Button asChild variant="outline" size="sm">
            <Link href={`/recibos/${receipt.id}`}>
              <Printer className="size-4" />
              Vista
            </Link>
          </Button>
          {receipt.status !== "anulado" ? (
            <Button asChild variant="outline" size="sm">
              <Link href={`/recibos/${receipt.id}/nota-entrega`}>
                <ClipboardList className="size-4" />
                Sin precios
              </Link>
            </Button>
          ) : null}
        </div>
      </CardHeader>
      <CardContent className="space-y-4">
        <div className="grid gap-3 sm:grid-cols-3">
          <div className="rounded-md border p-3">
            <p className="text-xs text-muted-foreground">Pedidos</p>
            <p className="text-xl font-semibold">{receipt.orders.length}</p>
          </div>
          <div className="rounded-md border p-3">
            <p className="text-xs text-muted-foreground">Productos entregados</p>
            <p className="text-xl font-semibold">{receipt.lines.length}</p>
          </div>
          <div className="rounded-md border p-3">
            <p className="text-xs text-muted-foreground">Total</p>
            <p className="text-xl font-semibold">
              {receipt.hasPendingPrices
                ? receipt.pricingMode === "line_cost_markup" ? "Costo pendiente" : "Precio pendiente"
                : money(receipt.totalAmount)}
            </p>
          </div>
        </div>

        {receipt.pricingMode === "line_cost_markup" ?
          <ReceiptLineWorkspace receipt={receipt} relatedReceipts={relatedReceipts}
            comparisonUnits={comparisonUnits}
            hideMonthlySummary={true}
            emitAction={emitAction} emitPending={emitPending}
            voidAction={voidAction} voidPending={voidPending} /> : null}
        {receipt.pricingMode === "legacy" && receipt.status !== "borrador" ? (
          <div className="overflow-x-auto rounded-lg border">
            <table className={`w-full ${isSupervisor ? "min-w-[900px]" : "min-w-[1240px]"} text-xs`}>
              <thead className="bg-slate-100 text-left">
                <tr>{(isSupervisor ? ["Pedido", "Producto", "UD", "Cantidad", "Costo por unidad base", "Tarifa de venta", "Venta Bs", "Estado"] : [
                  "Pedido", "Producto", "UD", "Cantidad", "Dist. %", "Exig. %", "Clima %", "Extra. %",
                  "Costo por unidad base", "Precio anterior", "Tarifa de venta", "Precio ref. / @",
                  "Costo total Bs", "Venta Bs", "Utilidad Bs", "Estado"
                ]).map((label) =>
                  <th key={label} className="whitespace-nowrap px-2 py-2">{label}</th>)}</tr>
              </thead>
              <tbody className="divide-y">
                {receipt.lines.map((line) => (
                  <tr key={line.id}>
                    <td className="px-2 py-2 font-mono">{line.orderReference}</td>
                    <td className="px-2 py-2 font-medium">{line.productName}</td>
                    <td className="px-2 py-2">{line.baseUnitSymbol}</td>
                    <td className="px-2 py-2 text-right">{quantity(line.deliveredBaseQuantity)}</td>
                    {!isSupervisor ? [line.distanceFactorPercent, line.exigencyFactorPercent, line.weatherFactorPercent, line.extraordinaryFactorPercent].map((factor, index) =>
                      <td key={index} className="px-2 py-2 text-right">{factor}%</td>) : null}
                    <td className="px-2 py-2 text-right">{line.costBaseUnitSnapshot === null ? "—" : money(Number(line.costBaseUnitSnapshot)) + "/" + line.baseUnitSymbol}</td>
                    {!isSupervisor ? <td className="px-2 py-2 text-right font-mono text-slate-600">{line.previousSalePrice !== null ? `${money(line.previousSalePrice)}/${line.previousSaleUnitSymbol ?? "unidad no documentada"} · ${line.previousSaleReceiptNumber ?? ""}` : "Sin venta anterior emitida"}</td> : null}
                    <td className="px-2 py-2 text-right font-semibold">{line.finalUnitPrice === null ? "—" : money(line.finalUnitPrice) + "/" + line.baseUnitSymbol}</td>
                    {!isSupervisor ? <>
                      <td className="px-2 py-2 text-right font-mono text-slate-600">{line.salePricePerArroba !== null ? money(line.salePricePerArroba) : "Sin equivalencia"}</td>
                      <td className="px-2 py-2 text-right">{line.costTotalPrecise === null ? "—" : money(Number(line.costTotalPrecise))}</td>
                    </> : null}
                    <td className="px-2 py-2 text-right">{line.saleTotalPrecise === null ? line.lineTotal === null ? "—" : money(line.lineTotal) : money(Number(line.saleTotalPrecise))}</td>
                    {!isSupervisor ? <td className="px-2 py-2 text-right">{line.profitTotalPrecise === null ? "—" : money(Number(line.profitTotalPrecise))}</td> : null}
                    <td className="px-2 py-2">{statusLabels[receipt.status]}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ) : null}
        {receipt.status === "borrador" ? (
          receipt.pricingMode === "line_cost_markup" ? null :
          <details className="rounded-lg border border-amber-200 bg-amber-50 p-3">
            <summary className="cursor-pointer text-sm font-medium text-amber-950">
              Borrador anterior · abrir editor histórico
            </summary>
            <p className="my-2 text-xs text-amber-900">
              Este borrador se creó antes del cálculo por producto. Sus factores generales
              pertenecen solo al modelo anterior; los recibos nuevos usan factores por línea.
            </p>
            <DraftEditor
              receipt={receipt}
              updateAction={updateAction}
              updatePending={updatePending}
              emitAction={emitAction}
              emitPending={emitPending}
              voidAction={voidAction}
              voidPending={voidPending}
              comparisonUnits={comparisonUnits}
              isSupervisor={isSupervisor}
            />
          </details>
        ) : receipt.status === "emitido" ? (
          <div className="space-y-3">
            {actionMessage(trackingState)}
            <form action={trackingAction} className="grid gap-3 rounded-lg border bg-slate-50 p-3 md:grid-cols-[1fr_1fr_auto] md:items-end">
              <input type="hidden" name="receipt_id" value={receipt.id} />
              <label className="space-y-1 text-sm font-medium">
                Recibo entregado al cliente
                <select name="receipt_sent" defaultValue={receipt.receiptSentAt ? "true" : "false"} className="block h-10 w-full rounded-md border bg-white px-3 text-sm">
                  <option value="false">No enviado</option>
                  <option value="true">Enviado</option>
                </select>
              </label>
              <label className="space-y-1 text-sm font-medium">
                Estado de pago manual
                <select name="payment_status" defaultValue={receipt.paymentStatus} className="block h-10 w-full rounded-md border bg-white px-3 text-sm">
                  <option value="pendiente">Pendiente</option>
                  <option value="pagado">Pagado</option>
                  <option value="cobrado">Cobrado</option>
                </select>
              </label>
              <Button type="submit" disabled={trackingPending}>
                <Save className="size-4" />
                {trackingPending ? "Guardando..." : "Guardar control"}
              </Button>
              <p className="text-xs text-muted-foreground md:col-span-3">
                Control informativo y manual; no registra caja, transferencia ni movimiento financiero.
              </p>
            </form>
            <form action={voidAction} className="flex flex-wrap gap-2">
              <input type="hidden" name="receipt_id" value={receipt.id} />
              <Input
                name="reason"
                required
                placeholder="Motivo de anulacion"
                className="h-9 w-72"
              />
              <Button type="submit" variant="outline" disabled={voidPending}>
                <Ban className="size-4" />
                Anular emitido
              </Button>
            </form>
          </div>
        ) : (
          <p className="rounded-md bg-muted p-3 text-sm text-muted-foreground">
            Anulado: {receipt.voidReason ?? "Sin motivo visible"}
          </p>
        )}

        <p className="rounded-md border border-amber-200 bg-amber-50 p-3 text-sm text-amber-800">
          No constituye factura fiscal ni comprobante de pago.
        </p>
      </CardContent>
    </Card>
  );
}

function currentBoliviaMonth() {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: "America/La_Paz",
    year: "numeric",
    month: "2-digit",
  }).formatToParts(new Date());
  const values = Object.fromEntries(parts.map((part) => [part.type, part.value]));
  return `${values.year}-${values.month}`;
}

function ReceiptCustomerSelector({
  receipts,
  selectedCustomerId,
  onSelect,
}: {
  receipts: QbReceipt[];
  selectedCustomerId: string | null;
  onSelect: (customerId: string | null) => void;
}) {
  const [search, setSearch] = useState("");
  const customers = [...receipts.reduce((groups, receipt) => {
    const current = groups.get(receipt.customerId);
    groups.set(receipt.customerId, {
      id: receipt.customerId,
      name: receipt.customerName,
      count: (current?.count ?? 0) + 1,
    });
    return groups;
  }, new Map<string, { id: string; name: string; count: number }>()).values()]
    .sort((left, right) => left.name.localeCompare(right.name, "es"));

  if (selectedCustomerId) {
    const selected = customers.find((customer) => customer.id === selectedCustomerId);
    return (
      <div className="flex flex-wrap items-center gap-3">
        <Button type="button" variant="outline" size="sm" onClick={() => onSelect(null)}>
          ← Volver a clientes
        </Button>
        <span className="text-sm font-semibold">{selected?.name ?? "Cliente"}</span>
        {selected ? <Badge variant="secondary">{selected.count}</Badge> : null}
      </div>
    );
  }

  return (
    <div className="space-y-3">
      <Input
        aria-label="Buscar cliente"
        placeholder="Buscar cliente..."
        value={search}
        onChange={(event) => setSearch(event.target.value)}
        className="max-w-sm"
      />
      <div className="grid gap-2 sm:grid-cols-2 lg:grid-cols-3 xl:grid-cols-4">
        {customers.filter((customer) => customer.name.toLocaleLowerCase("es").includes(search.trim().toLocaleLowerCase("es")))
          .map((customer) => (
            <button
              key={customer.id}
              type="button"
              onClick={() => onSelect(customer.id)}
              className="flex min-h-14 cursor-pointer items-center justify-between gap-3 rounded-lg border bg-background px-3 py-2 text-left text-sm font-medium transition-colors hover:border-emerald-400 hover:bg-emerald-50 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-emerald-700"
            >
              <span className="min-w-0 truncate">{customer.name}</span>
              <Badge variant="secondary" className="shrink-0 rounded-full">{customer.count}</Badge>
            </button>
          ))}
      </div>
      {!customers.length ? <p className="text-sm text-muted-foreground">No hay recibos en esta sección.</p> : null}
    </div>
  );
}

function ReceiptGeneralSummary({ receipts }: { receipts: QbReceipt[] }) {
  const [customerId, setCustomerId] = useState("all");
  const [month, setMonth] = useState("all");
  const [year, setYear] = useState("all");
  const [startDate, setStartDate] = useState("");
  const [endDate, setEndDate] = useState("");
  const customers = [...new Map(receipts.map((receipt) =>
    [receipt.customerId, receipt.customerName])).entries()];
  const withKnownCosts = receipts.filter((receipt) => receipt.costTotalPrecise !== null
    || (receipt.lines.length > 0 && receipt.lines.every((line) => line.purchaseCostTotal !== null)));
  const rows = withKnownCosts.map((receipt) => ({
    customerId: receipt.customerId,
    date: (receipt.periodEnd ?? receipt.issuedAt ?? receipt.createdAt).slice(0, 10),
    status: receipt.status,
    receiptSentAt: receipt.receiptSentAt,
    paymentStatus: receipt.paymentStatus,
    costTotal: receipt.costTotalPrecise ?? receipt.lines.reduce((sum, line) => sum + (line.purchaseCostTotal ?? 0), 0),
    saleTotal: receipt.saleTotalPrecise ?? receipt.totalAmount,
  }));
  const summary = summarizeReceipts(rows, {
    customerId: customerId === "all" ? undefined : customerId,
    month: month === "all" ? undefined : Number(month),
    year: year === "all" ? undefined : Number(year),
    startDate: startDate || undefined, endDate: endDate || undefined,
  });
  const trackingByCustomer = new Map(summary.customers.map((item) => [
    item.customerId,
    summarizeReceiptTracking(summary.selected.filter((receipt) => receipt.customerId === item.customerId)),
  ]));
  const totalTracking = summarizeReceiptTracking(summary.selected);
  const years = [...new Set(receipts.map((receipt) =>
    (receipt.periodEnd ?? receipt.issuedAt ?? receipt.createdAt).slice(0, 4)))].sort().reverse();
  const trackingTone = {
    positive: "border-emerald-200 bg-emerald-50 text-emerald-800",
    negative: "border-rose-200 bg-rose-50 text-rose-800",
    pending: "border-amber-200 bg-amber-50 text-amber-900",
  } as const;
  const trackingCount = (
    count: number,
    singular: string,
    plural: string,
    tone: keyof typeof trackingTone,
  ) => (
    <span className={`inline-flex whitespace-nowrap rounded-full border px-2 py-1 text-[11px] font-semibold tabular-nums ${trackingTone[tone]}`}>
      {count} {count === 1 ? singular : plural}
    </span>
  );
  return <div className="space-y-3 rounded-lg border bg-white p-3">
    <div className="flex flex-wrap items-end gap-2 text-xs">
      <label>Cliente<select className="ml-1 h-8 rounded border px-2" value={customerId}
        onChange={(event) => setCustomerId(event.target.value)}>
        <option value="all">Todos</option>{customers.map(([id,name]) =>
          <option key={id} value={id}>{name}</option>)}</select></label>
      <label>Año<select className="ml-1 h-8 rounded border px-2" value={year}
        onChange={(event) => setYear(event.target.value)}><option value="all">Todos</option>
        {years.map((item) => <option key={item}>{item}</option>)}</select></label>
      <label>Mes<select className="ml-1 h-8 rounded border px-2" value={month}
        onChange={(event) => setMonth(event.target.value)}><option value="all">Todos</option>
        {Array.from({length: 12},(_,index) => index + 1).map((item) =>
          <option key={item} value={item}>{item}</option>)}</select></label>
      <label>Desde<input type="date" className="ml-1 h-8 rounded border px-2" value={startDate}
        onChange={(event) => setStartDate(event.target.value)} /></label>
      <label>Hasta<input type="date" className="ml-1 h-8 rounded border px-2" value={endDate}
        onChange={(event) => setEndDate(event.target.value)} /></label>
    </div>
    <p className="text-xs text-muted-foreground">Solo recibos emitidos con costo conocido. Los históricos sin costo no se incluyen en utilidad.</p>
    <div className="overflow-x-auto"><table className="w-full text-sm">
      <thead className="bg-slate-100 text-left text-xs"><tr>
        <th className="px-2 py-2">Cliente</th><th className="px-2 py-2 text-right">Recibos</th>
        <th className="px-2 py-2 text-right">Enviados</th><th className="px-2 py-2 text-right">No enviados</th>
        <th className="px-2 py-2 text-right">Pagados</th><th className="px-2 py-2 text-right">Pendientes de pago</th>
        <th className="px-2 py-2 text-right">Costo Bs</th><th className="px-2 py-2 text-right">Venta Bs</th>
        <th className="px-2 py-2 text-right">Utilidad Bs</th><th className="px-2 py-2 text-right">% Utilidad</th>
      </tr></thead><tbody>
      {summary.customers.map((item) => <tr key={item.customerId} className="border-t">
        <td className="px-2 py-2">{customers.find(([id]) => id === item.customerId)?.[1] ?? "Cliente"}</td>
        <td className="px-2 py-2 text-right">{item.count}</td>
        <td className="px-2 py-2 text-right">{trackingCount(trackingByCustomer.get(item.customerId)?.sent ?? 0, "enviado", "enviados", "positive")}</td>
        <td className="px-2 py-2 text-right">{trackingCount(trackingByCustomer.get(item.customerId)?.pendingSend ?? 0, "no enviado", "no enviados", "negative")}</td>
        <td className="px-2 py-2 text-right">{trackingCount(trackingByCustomer.get(item.customerId)?.paid ?? 0, "pagado", "pagados", "positive")}</td>
        <td className="px-2 py-2 text-right">{trackingCount(trackingByCustomer.get(item.customerId)?.pendingPayment ?? 0, "pendiente de pago", "pendientes de pago", "pending")}</td>
        <td className="px-2 py-2 text-right">{money(Number(item.costTotal))}</td>
        <td className="px-2 py-2 text-right">{money(Number(item.saleTotal))}</td>
        <td className="px-2 py-2 text-right">{money(Number(item.profitTotal))}</td>
        <td className="px-2 py-2 text-right">{Number(item.marginPercent).toFixed(2)}%</td>
      </tr>)}
      </tbody><tfoot className="border-t bg-emerald-50 font-semibold"><tr>
        <td className="px-2 py-2">TOTAL GENERAL</td><td className="px-2 py-2 text-right">{summary.selected.length}</td>
        <td className="px-2 py-2 text-right">{trackingCount(totalTracking.sent, "enviado", "enviados", "positive")}</td>
        <td className="px-2 py-2 text-right">{trackingCount(totalTracking.pendingSend, "no enviado", "no enviados", "negative")}</td>
        <td className="px-2 py-2 text-right">{trackingCount(totalTracking.paid, "pagado", "pagados", "positive")}</td>
        <td className="px-2 py-2 text-right">{trackingCount(totalTracking.pendingPayment, "pendiente de pago", "pendientes de pago", "pending")}</td>
        <td className="px-2 py-2 text-right">{money(Number(summary.total.costTotal))}</td>
        <td className="px-2 py-2 text-right">{money(Number(summary.total.saleTotal))}</td>
        <td className="px-2 py-2 text-right">{money(Number(summary.total.profitTotal))}</td>
        <td className="px-2 py-2 text-right">{Number(summary.total.marginPercent).toFixed(2)}%</td>
      </tr></tfoot></table></div>
  </div>;
}

function ReceiptHistoryPanel({
  receipts,
  renderReceipts,
  isSupervisor = false,
}: {
  receipts: QbReceipt[];
  renderReceipts: (items: QbReceipt[]) => React.ReactNode;
  isSupervisor?: boolean;
}) {
  const [customerId, setCustomerId] = useState<string | null>(null);
  const [month, setMonth] = useState(currentBoliviaMonth);
  const activeCustomerId = receipts.some((receipt) => receipt.customerId === customerId) ? customerId : null;
  const customerReceipts = receipts.filter((receipt) => receipt.customerId === activeCustomerId);
  const monthlyReceipts = customerReceipts.filter((receipt) => {
    const date = receipt.periodEnd ?? receipt.issuedAt ?? receipt.createdAt;
    return receipt.status === "emitido" && date?.slice(0, 7) === month;
  });
  const knownCostReceipts = monthlyReceipts.filter((receipt) => receipt.costTotalPrecise !== null
    || (receipt.lines.length > 0 && receipt.lines.every((line) => line.purchaseCostTotal !== null)));
  const summary = summarizeReceipts(knownCostReceipts.map((receipt) => ({
    customerId: receipt.customerId,
    date: (receipt.periodEnd ?? receipt.issuedAt ?? receipt.createdAt).slice(0, 10),
    status: receipt.status,
    costTotal: receipt.costTotalPrecise ?? receipt.lines.reduce((sum, line) => sum + (line.purchaseCostTotal ?? 0), 0),
    saleTotal: receipt.saleTotalPrecise ?? receipt.totalAmount,
  })));

  return (
    <div className="space-y-4">
      <ReceiptCustomerSelector receipts={receipts} selectedCustomerId={activeCustomerId} onSelect={setCustomerId} />
      {activeCustomerId ? (
        <>
          <div className="space-y-4">{renderReceipts(customerReceipts)}</div>
          {!isSupervisor ? <Card>
            <CardHeader><CardTitle>Resumen mensual</CardTitle></CardHeader>
            <CardContent className="space-y-3">
              <label className="block max-w-56 space-y-1 text-sm font-medium">Mes
                <Input type="month" value={month} onChange={(event) => setMonth(event.target.value)} />
              </label>
              <div className="overflow-x-auto rounded-lg border">
                <table className="w-full min-w-[700px] table-auto text-sm">
                  <thead className="bg-slate-100 text-left text-xs uppercase">
                    <tr><th className="px-3 py-2">Pedido / Recibo</th><th className="px-3 py-2">Fecha</th>
                      <th className="px-3 py-2 text-right">Utilidad Bs</th><th className="px-3 py-2 text-right">Venta Bs</th>
                      <th className="px-3 py-2">Estado</th><th className="px-3 py-2 text-right">% Utilidad</th></tr>
                  </thead>
                  <tbody className="divide-y">
                    {monthlyReceipts.map((receipt) => {
                      const knownCost = receipt.costTotalPrecise ?? (receipt.lines.length > 0 && receipt.lines.every((line) => line.purchaseCostTotal !== null)
                        ? receipt.lines.reduce((sum, line) => sum + (line.purchaseCostTotal ?? 0), 0) : null);
                      const sale = Number(receipt.saleTotalPrecise ?? receipt.totalAmount);
                      const profit = knownCost === null ? null : sale - Number(knownCost);
                      return <tr key={receipt.id}>
                        <td className="px-3 py-2 font-mono text-xs">{receipt.orders.map((order) => order.orderReference).join(", ")} / {receipt.number}</td>
                        <td className="whitespace-nowrap px-3 py-2">{formatBoliviaDate(receipt.issuedAt ?? receipt.createdAt, "short")}</td>
                        <td className="whitespace-nowrap px-3 py-2 text-right tabular-nums">{profit === null ? "Sin costo histórico" : money(profit)}</td>
                        <td className="whitespace-nowrap px-3 py-2 text-right tabular-nums">{money(sale)}</td>
                        <td className="px-3 py-2">{statusLabels[receipt.status]}</td>
                        <td className="whitespace-nowrap px-3 py-2 text-right tabular-nums">{profit === null || sale === 0 ? "—" : `${(profit / sale * 100).toFixed(2)}%`}</td>
                      </tr>;
                    })}
                    {!monthlyReceipts.length ? <tr><td colSpan={6} className="px-3 py-6 text-center text-muted-foreground">Sin recibos emitidos en este mes.</td></tr> : null}
                  </tbody>
                  <tfoot className="border-t bg-emerald-50 font-semibold">
                    <tr><td colSpan={2} className="px-3 py-2">TOTAL MENSUAL</td>
                      <td className="px-3 py-2 text-right tabular-nums">{money(Number(summary.total.profitTotal))}</td>
                      <td className="px-3 py-2 text-right tabular-nums">{money(Number(summary.total.saleTotal))}</td>
                      <td className="px-3 py-2">{knownCostReceipts.length} con costo</td>
                      <td className="px-3 py-2 text-right tabular-nums">{Number(summary.total.marginPercent).toFixed(2)}%</td></tr>
                  </tfoot>
                </table>
              </div>
              {knownCostReceipts.length !== monthlyReceipts.length ? <p className="text-xs text-amber-700">Los recibos históricos sin costo no se incluyen en los totales de utilidad.</p> : null}
            </CardContent>
          </Card> : null}
        </>
      ) : null}
    </div>
  );
}

function ReceiptCustomerView({
  receipts,
  children,
}: {
  receipts: QbReceipt[];
  children: (items: QbReceipt[]) => React.ReactNode;
}) {
  const [customerId, setCustomerId] = useState<string | null>(null);
  const activeCustomerId = receipts.some((receipt) => receipt.customerId === customerId) ? customerId : null;
  return (
    <div className="space-y-4">
      <ReceiptCustomerSelector receipts={receipts} selectedCustomerId={activeCustomerId} onSelect={setCustomerId} />
      {activeCustomerId ? children(receipts.filter((receipt) => receipt.customerId === activeCustomerId)) : null}
    </div>
  );
}

function ReceiptMonthlySummaryTab({ receipts }: { receipts: QbReceipt[] }) {
  const [customerId, setCustomerId] = useState("all");
  const [month, setMonth] = useState(currentBoliviaMonth);
  const customers = [...new Map(receipts.map((receipt) =>
    [receipt.customerId, receipt.customerName])).entries()]
    .sort((left, right) => left[1].localeCompare(right[1], "es"));
  const monthlyReceipts = receipts.filter((receipt) => {
    if (receipt.status !== "emitido") return false;
    if (customerId !== "all" && receipt.customerId !== customerId) return false;
    const date = receipt.periodEnd ?? receipt.issuedAt ?? receipt.createdAt;
    return date?.slice(0, 7) === month;
  });
  const knownCostReceipts = monthlyReceipts.filter((receipt) => receipt.costTotalPrecise !== null
    || (receipt.lines.length > 0 && receipt.lines.every((line) => line.purchaseCostTotal !== null)));
  const summary = summarizeReceipts(knownCostReceipts.map((receipt) => ({
    customerId: receipt.customerId,
    date: (receipt.periodEnd ?? receipt.issuedAt ?? receipt.createdAt).slice(0, 10),
    status: receipt.status,
    costTotal: receipt.costTotalPrecise ?? receipt.lines.reduce((sum, line) => sum + (line.purchaseCostTotal ?? 0), 0),
    saleTotal: receipt.saleTotalPrecise ?? receipt.totalAmount,
  })));
  const tracking = summarizeReceiptTracking(monthlyReceipts);

  return (
    <div className="space-y-3 rounded-lg border bg-white p-3">
      <div className="flex flex-wrap items-end gap-3 text-xs">
        <label className="flex flex-col gap-1 font-medium">
          Cliente
          <select
            className="block h-9 rounded-md border bg-white px-2 text-sm font-normal"
            value={customerId}
            onChange={(event) => setCustomerId(event.target.value)}
          >
            <option value="all">Todos los clientes</option>
            {customers.map(([id, name]) => (
              <option key={id} value={id}>{name}</option>
            ))}
          </select>
        </label>
        <label className="flex flex-col gap-1 font-medium">
          Mes
          <Input
            type="month"
            className="h-9 w-44 text-sm font-normal"
            value={month}
            onChange={(event) => setMonth(event.target.value)}
          />
        </label>
        <div className="ml-auto flex flex-wrap gap-2 pb-1 text-xs">
          <span className="rounded-full border border-emerald-200 bg-emerald-50 px-2.5 py-1 font-semibold text-emerald-800">{tracking.sent} enviados</span>
          <span className="rounded-full border border-rose-200 bg-rose-50 px-2.5 py-1 font-semibold text-rose-800">{tracking.pendingSend} no enviados</span>
          <span className="rounded-full border border-emerald-200 bg-emerald-50 px-2.5 py-1 font-semibold text-emerald-800">{tracking.paid} pagados</span>
          <span className="rounded-full border border-amber-200 bg-amber-50 px-2.5 py-1 font-semibold text-amber-900">{tracking.pendingPayment} pendientes de pago</span>
        </div>
      </div>
      <div className="overflow-x-auto rounded-lg border">
        <table className="w-full min-w-[760px] text-sm">
          <thead className="bg-slate-100 text-left text-xs uppercase">
            <tr>
              <th className="px-3 py-2">Cliente</th>
              <th className="px-3 py-2">Pedido / Recibo</th>
              <th className="px-3 py-2">Fecha</th>
              <th className="px-3 py-2">Pago</th>
              <th className="px-3 py-2 text-right">Costo Bs</th>
              <th className="px-3 py-2 text-right">Venta Bs</th>
              <th className="px-3 py-2 text-right">Utilidad Bs</th>
              <th className="px-3 py-2 text-right">% Utilidad</th>
            </tr>
          </thead>
          <tbody className="divide-y">
            {monthlyReceipts.map((receipt) => {
              const knownCost = receipt.costTotalPrecise ?? (receipt.lines.length > 0 && receipt.lines.every((line) => line.purchaseCostTotal !== null)
                ? receipt.lines.reduce((sum, line) => sum + (line.purchaseCostTotal ?? 0), 0) : null);
              const sale = Number(receipt.saleTotalPrecise ?? receipt.totalAmount);
              const profit = knownCost === null ? null : sale - Number(knownCost);
              return (
                <tr key={receipt.id} className="hover:bg-slate-50">
                  <td className="px-3 py-2 font-medium">{receipt.customerName}</td>
                  <td className="px-3 py-2 font-mono text-xs">
                    <Link href={`/recibos/${receipt.id}`} className="text-emerald-800 underline">
                      {receipt.orders.map((order) => order.orderReference).join(", ")} / {receipt.number}
                    </Link>
                  </td>
                  <td className="whitespace-nowrap px-3 py-2">{(receipt.periodEnd ?? receipt.issuedAt ?? receipt.createdAt).slice(0, 10)}</td>
                  <td className="px-3 py-2 uppercase text-xs">{receipt.paymentStatus}</td>
                  <td className="whitespace-nowrap px-3 py-2 text-right tabular-nums">{knownCost === null ? "Sin costo" : money(Number(knownCost))}</td>
                  <td className="whitespace-nowrap px-3 py-2 text-right tabular-nums">{money(sale)}</td>
                  <td className="whitespace-nowrap px-3 py-2 text-right tabular-nums">{profit === null ? "Sin costo histórico" : money(profit)}</td>
                  <td className="whitespace-nowrap px-3 py-2 text-right tabular-nums">{profit === null || sale === 0 ? "—" : `${(profit / sale * 100).toFixed(2)}%`}</td>
                </tr>
              );
            })}
            {!monthlyReceipts.length ? (
              <tr>
                <td colSpan={8} className="px-3 py-6 text-center text-muted-foreground">
                  Sin recibos emitidos en este mes.
                </td>
              </tr>
            ) : null}
          </tbody>
          <tfoot className="border-t bg-emerald-50 font-semibold">
            <tr>
              <td colSpan={4} className="px-3 py-2">TOTAL MENSUAL ({knownCostReceipts.length} con costo)</td>
              <td className="px-3 py-2 text-right tabular-nums">{money(Number(summary.total.costTotal))}</td>
              <td className="px-3 py-2 text-right tabular-nums">{money(Number(summary.total.saleTotal))}</td>
              <td className="px-3 py-2 text-right tabular-nums">{money(Number(summary.total.profitTotal))}</td>
              <td className="px-3 py-2 text-right tabular-nums">{Number(summary.total.marginPercent).toFixed(2)}%</td>
            </tr>
          </tfoot>
        </table>
      </div>
      {knownCostReceipts.length !== monthlyReceipts.length ? (
        <p className="text-xs text-amber-700">
          Hay recibos históricos sin costo; no se incluyen en los totales de utilidad.
        </p>
      ) : null}
    </div>
  );
}

export function QbReceiptsManagement({
  receipts,
  pendingGroups,
  comparisonUnits,
  initialSection,
  error,
  userRole,
}: {
  receipts: QbReceipt[];
  pendingGroups: QbReceiptCustomerGroup[];
  comparisonUnits: QbReceiptComparisonUnit[];
  initialSection?: "pendientes" | "borradores" | "emitidos" | "historial" | "mensual" | "general";
  error?: string;
  userRole: UserRole;
}) {
  const isSupervisor = userRole === "supervisor";
  const [createState, createAction, createPending] = useActionState(
    createQbReceiptDraftAction,
    initialState,
  );
  const [updateState, updateAction, updatePending] = useActionState(
    updateQbReceiptDraftAction,
    initialState,
  );
  const [emitState, emitAction, emitPending] = useActionState(
    emitQbReceiptAction,
    initialState,
  );
  const [voidState, voidAction, voidPending] = useActionState(
    voidQbReceiptAction,
    initialState,
  );
  const draftCount = receipts.filter(
    (receipt) => receipt.status === "borrador",
  ).length;
  const legacyDraftCount = receipts.filter(
    (receipt) => receipt.status === "borrador" && receipt.pricingMode === "legacy",
  ).length;
  const issuedReceipts = receipts.filter((receipt) => receipt.status === "emitido");
  const historyReceipts = receipts.filter((receipt) => receipt.status !== "borrador");
  const issuedCount = issuedReceipts.length;
  const pendingCount = pendingGroups.reduce(
    (total, group) => total + group.orders.length,
    0,
  );
  const defaultSection =
    initialSection ??
    (pendingCount > 0 ? "pendientes" : draftCount > 0 ? "borradores" : "emitidos");

  function receiptCards(items: QbReceipt[], emptyMessage: string, hideMonthlySummary = false) {
    if (!items.length) {
      return (
        <Card>
          <CardContent className="p-8 text-center text-sm text-muted-foreground">
            {emptyMessage}
          </CardContent>
        </Card>
      );
    }

    return items.map((receipt) => (
      <ReceiptCard
        key={receipt.id}
        receipt={receipt}
        relatedReceipts={receipts}
        hideMonthlySummary={hideMonthlySummary}
        comparisonUnits={comparisonUnits}
        updateAction={updateAction}
        updatePending={updatePending}
        emitAction={emitAction}
        emitPending={emitPending}
        voidAction={voidAction}
        voidPending={voidPending}
        isSupervisor={isSupervisor}
      />
    ));
  }

  return (
    <div className="space-y-5">
      {error ? (
        <Alert variant="destructive">
          <AlertTitle>No se pudieron cargar los recibos</AlertTitle>
          <AlertDescription>{error}</AlertDescription>
        </Alert>
      ) : null}


      <div className="space-y-2">
        {actionMessage(createState)}
        {actionMessage(updateState)}
        {actionMessage(emitState)}
        {actionMessage(voidState)}
      </div>

      <Tabs defaultValue={defaultSection} className="space-y-5">
        <TabsList className="group-data-horizontal/tabs:h-auto h-auto w-full flex-wrap justify-start rounded-xl bg-muted/70 p-1">
          <TabsTrigger value="pendientes" className="h-auto min-h-11 flex-none px-4">
            <ListChecks className="size-4" />
            Por crear
            <Badge variant="secondary" className="ml-1 rounded-full">{pendingCount}</Badge>
          </TabsTrigger>
          <TabsTrigger value="borradores" className="h-auto min-h-11 flex-none px-4">
            <FileText className="size-4" />
            Borradores
            <Badge variant="secondary" className="ml-1 rounded-full">{draftCount}</Badge>
          </TabsTrigger>
          <TabsTrigger value="emitidos" className="h-auto min-h-11 flex-none px-4">
            <CheckCircle2 className="size-4" />
            Emitidos
            <Badge variant="secondary" className="ml-1 rounded-full">{issuedCount}</Badge>
          </TabsTrigger>
          <TabsTrigger value="historial" className="h-auto min-h-11 flex-none px-4">
            <History className="size-4" />
            Historial por cliente
          </TabsTrigger>
          {!isSupervisor ? <TabsTrigger value="mensual" className="h-auto min-h-11 flex-none px-4">Resumen mensual</TabsTrigger> : null}
          {!isSupervisor ? <TabsTrigger value="general" className="h-auto min-h-11 flex-none px-4">Resumen general</TabsTrigger> : null}
        </TabsList>

        <TabsContent value="pendientes" className="space-y-4">
          <p className="text-sm text-muted-foreground">
            Elige un cliente y los pedidos entregados que deseas reunir en un recibo.
          </p>
          <CreateReceiptPanel groups={pendingGroups} action={createAction} pending={createPending} />
        </TabsContent>

        <TabsContent id="borradores" value="borradores" className="scroll-mt-28 space-y-4">
            <p className="text-sm text-muted-foreground">
            {isSupervisor ? "Completa el precio de la operación y los costos unitarios autorizados, revisa el documento y emítelo cuando esté listo." : "Completa precios y costos, revisa el documento y emítelo cuando esté listo."}
          </p>
          {legacyDraftCount > 0 ? (
            <p className="rounded-lg border border-amber-200 bg-amber-50 p-3 text-sm text-amber-950">
              {legacyDraftCount} {legacyDraftCount === 1 ? "borrador es anterior" : "borradores son anteriores"} al cálculo por producto.
              Conservan su editor histórico. Los recibos creados desde Por crear muestran la nueva tabla por producto.
            </p>
          ) : null}
          <ReceiptCustomerView receipts={receipts.filter((receipt) => receipt.status === "borrador")}>
            {(items) => receiptCards(items, "No hay borradores pendientes.")}
          </ReceiptCustomerView>
        </TabsContent>

        <TabsContent value="emitidos" className="space-y-4">
          <p className="text-sm text-muted-foreground">
            Consulta, imprime y registra manualmente si el recibo fue enviado y pagado.
          </p>
          <ReceiptCustomerView receipts={issuedReceipts}>
            {(items) => receiptCards(items, "Todavía no hay recibos emitidos.")}
          </ReceiptCustomerView>
        </TabsContent>

        <TabsContent value="historial">
          <ReceiptHistoryPanel receipts={historyReceipts} isSupervisor={isSupervisor} renderReceipts={(items) => receiptCards(items, "No hay historial para este cliente.", true)} />
        </TabsContent>
        {!isSupervisor ? <TabsContent value="mensual"><ReceiptMonthlySummaryTab receipts={receipts} /></TabsContent> : null}
        {!isSupervisor ? <TabsContent value="general"><ReceiptGeneralSummary receipts={receipts} /></TabsContent> : null}
      </Tabs>
    </div>
  );
}
