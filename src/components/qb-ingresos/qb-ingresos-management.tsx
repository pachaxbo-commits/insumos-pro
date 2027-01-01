"use client";

import type { ChangeEvent, ReactNode } from "react";
import { useActionState, useEffect, useMemo, useRef, useState, useTransition } from "react";
import {
  AlertTriangle,
  CheckCircle2,
  ClipboardCheck,
  PackageCheck,
  PackageOpen,
  Save,
  Scale,
  Split,
  XCircle,
} from "lucide-react";

import {
  annulQbMerchandiseReceiptAction,
  confirmQbMerchandiseReceiptAction,
  createQbMerchandiseReceiptAction,
  saveQbMerchandiseClassificationAction,
} from "@/lib/qb-ingresos/actions";
import { formatCurrency, formatNumber } from "@/lib/format";
import { getActiveReceptionSources } from "@/lib/qb-ingresos/reception-sources";
import { cn } from "@/lib/utils";
import { useActionToast } from "@/hooks/use-action-toast";
import type {
  ProductWithRelations,
  QbProductAllowedUnit,
  QbProductClassificationOutput,
  QbProductPresentation,
  QbProductUnitSettings,
  QbUnit,
} from "@/types/products";
import type {
  QbIngresosData,
  QbMerchandiseReceiptLineWithRelations,
  QbMerchandiseReceiptStatus,
  QbMerchandiseReceiptWithRelations,
} from "@/types/qb-ingresos";
import { Alert, AlertDescription, AlertTitle } from "@/components/ui/alert";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { ProductCombobox } from "@/components/products/product-combobox";

type ActionState = {
  success: boolean;
  message?: string;
};

type QbIngresosManagementProps = QbIngresosData & {
  canManage: boolean;
};

const initialState: ActionState = { success: false };

function FormMessage({ state }: { state: ActionState }) {
  if (!state.message) return null;

  return (
    <p
      className={cn(
        "rounded-xl px-3 py-2 text-sm",
        state.success ? "bg-emerald-50 text-emerald-700" : "bg-rose-50 text-rose-700",
      )}
    >
      {state.message}
    </p>
  );
}

function NativeSelect({
  name,
  defaultValue,
  value,
  onChange,
  children,
  disabled,
}: {
  name: string;
  defaultValue?: string;
  value?: string;
  onChange?: (event: ChangeEvent<HTMLSelectElement>) => void;
  children: ReactNode;
  disabled?: boolean;
}) {
  return (
    <select
      name={name}
      defaultValue={defaultValue}
      value={value}
      onChange={onChange}
      disabled={disabled}
      className="flex h-10 w-full rounded-xl border border-input bg-white/70 px-3 text-sm outline-none transition-colors focus-visible:border-ring focus-visible:ring-3 focus-visible:ring-ring/30 disabled:cursor-not-allowed disabled:opacity-60"
    >
      {children}
    </select>
  );
}

function StatusBadge({ status }: { status: QbMerchandiseReceiptStatus }) {
  const styles: Record<QbMerchandiseReceiptStatus, string> = {
    borrador: "border-amber-200 bg-amber-50 text-amber-700",
    confirmado: "border-emerald-200 bg-emerald-50 text-emerald-700",
    anulado: "border-slate-200 bg-slate-100 text-slate-600",
  };

  return (
    <Badge variant="outline" className={cn("rounded-full", styles[status])}>
      {status}
    </Badge>
  );
}

function unitLabel(unit: QbUnit | undefined) {
  if (!unit) return "N/D";
  return `${unit.name} (${unit.symbol})`;
}

function allowedUnitLabel(
  allowedUnit: QbProductAllowedUnit,
  unitsById: Map<string, QbUnit>,
  presentationsById: Map<string, QbProductPresentation>,
) {
  if (allowedUnit.unit_id) return unitLabel(unitsById.get(allowedUnit.unit_id));
  if (allowedUnit.presentation_id) {
    const presentation = presentationsById.get(allowedUnit.presentation_id);
    const baseUnit = presentation
      ? unitsById.get(presentation.base_unit_id)
      : undefined;
    if (!presentation) return "N/D";
    return `${presentation.name} — 1 ${presentation.symbol.toLocaleLowerCase("es")} = ${formatNumber(
      presentation.conversion_factor_to_base,
    )} ${baseUnit?.symbol ?? ""}`.trim();
  }

  return "N/D";
}

function getToday() {
  return new Date().toISOString().slice(0, 10);
}

function CreateReceiptForm({
  products,
  qbProductUnitSettings,
  qbProductAllowedUnits,
  qbProductPresentations,
  qbProductClassificationOutputs,
  qbUnits,
  presentationLoadError,
  canManage,
}: {
  products: ProductWithRelations[];
  qbProductUnitSettings: QbProductUnitSettings[];
  qbProductAllowedUnits: QbProductAllowedUnit[];
  qbProductPresentations: QbProductPresentation[];
  qbProductClassificationOutputs: QbProductClassificationOutput[];
  qbUnits: QbUnit[];
  presentationLoadError: boolean;
  canManage: boolean;
}) {
  const [state, formAction, pending] = useActionState(
    createQbMerchandiseReceiptAction,
    initialState,
  );
  useActionToast(state);
  const formRef = useRef<HTMLFormElement>(null);

  const settingsByProductId = useMemo(
    () => new Map(qbProductUnitSettings.map((settings) => [settings.product_id, settings])),
    [qbProductUnitSettings],
  );
  const unitsById = useMemo(() => new Map(qbUnits.map((unit) => [unit.id, unit])), [qbUnits]);
  const presentationsById = useMemo(
    () => new Map(qbProductPresentations.map((presentation) => [presentation.id, presentation])),
    [qbProductPresentations],
  );
  const activeQbProducts = products.filter((product) => {
    const settings = settingsByProductId.get(product.id);
    return product.is_active && settings?.is_qb_active;
  });
  const initialProductId = activeQbProducts[0]?.id ?? "";
  const [selectedProductId, setSelectedProductId] = useState(initialProductId);
  const [receptionOptionsProductId, setReceptionOptionsProductId] = useState(initialProductId);
  const [receptionOptionsLoading, startReceptionOptionsTransition] = useTransition();
  const [selectedAllowedUnitId, setSelectedAllowedUnitId] = useState(() =>
    getActiveReceptionSources({
      productId: activeQbProducts[0]?.id ?? "",
      allowedUnits: qbProductAllowedUnits,
      presentations: qbProductPresentations,
      units: qbUnits,
    })[0]?.id ?? "",
  );
  const [sourceQuantity, setSourceQuantity] = useState("");
  const selectedSettings = settingsByProductId.get(selectedProductId);
  const selectedProduct = activeQbProducts.find((product) => product.id === selectedProductId);
  const receptionUnits = receptionOptionsLoading
    ? []
    : getActiveReceptionSources({
        productId: receptionOptionsProductId,
        allowedUnits: qbProductAllowedUnits,
        presentations: qbProductPresentations,
        units: qbUnits,
      });
  const selectedOutputs = qbProductClassificationOutputs
    .filter(
      (output) =>
        output.source_product_id === selectedProductId
        && output.output_type === "product"
        && output.output_product_id
        && output.is_active,
    )
    .sort((a, b) => a.sort_order - b.sort_order);
  const productsById = new Map(products.map((product) => [product.id, product]));
  const requiresClassification = Boolean(
    selectedProduct?.requires_classification || selectedSettings?.is_classifiable,
  );
  const selectedAllowedUnit = receptionUnits.find(
    (allowedUnit) => allowedUnit.id === selectedAllowedUnitId,
  );
  const baseUnitId = selectedSettings?.base_inventory_unit_id
    ?? selectedSettings?.inventory_unit_id
    ?? selectedSettings?.base_unit_id;
  const baseUnit = unitsById.get(baseUnitId ?? "");
  const selectedPresentation = selectedAllowedUnit?.presentation_id
    ? presentationsById.get(selectedAllowedUnit.presentation_id)
    : undefined;
  const selectedUnit = selectedAllowedUnit?.unit_id
    ? unitsById.get(selectedAllowedUnit.unit_id)
    : undefined;
  const conversionFactor = selectedPresentation
    ? Number(selectedPresentation.conversion_factor_to_base)
    : selectedUnit && baseUnit
      ? Number(selectedUnit.conversion_factor_to_base) / Number(baseUnit.conversion_factor_to_base)
      : 0;
  const calculatedBaseQuantity = Number(sourceQuantity) > 0
    ? Number(sourceQuantity) * conversionFactor
    : 0;
  const sourceQuantityNumber = Number(sourceQuantity);
  const sourceQuantityValid = sourceQuantity.trim() !== ""
    && Number.isFinite(sourceQuantityNumber)
    && sourceQuantityNumber > 0;
  const missingFields = [
    !selectedProductId ? "producto" : null,
    receptionOptionsLoading ? "unidades y presentaciones" : null,
    !receptionOptionsLoading && !selectedAllowedUnit ? "unidad o presentación" : null,
    !sourceQuantityValid ? "cantidad positiva" : null,
    requiresClassification && !selectedOutputs.length ? "productos resultantes" : null,
  ].filter((field): field is string => Boolean(field));

  const [keepHeaderOnSave, setKeepHeaderOnSave] = useState(true);
  const [receiptDate, setReceiptDate] = useState(getToday);
  const [referenceCode, setReferenceCode] = useState("");
  const [supplierName, setSupplierName] = useState("");

  useEffect(() => {
    if (!state.success) return;
    const frame = window.requestAnimationFrame(() => {
      if (!keepHeaderOnSave) {
        formRef.current?.reset();
        setReceiptDate(getToday());
        setReferenceCode("");
        setSupplierName("");
      }
      setSelectedProductId("");
      setReceptionOptionsProductId("");
      setSelectedAllowedUnitId("");
      setSourceQuantity("");
    });

    return () => window.cancelAnimationFrame(frame);
  }, [state, keepHeaderOnSave]);

  function selectProduct(productId: string) {
    setSelectedProductId(productId);
    setSelectedAllowedUnitId("");
    setSourceQuantity("");
    startReceptionOptionsTransition(() => {
      setReceptionOptionsProductId(productId);
      setSelectedAllowedUnitId(
        getActiveReceptionSources({
          productId,
          allowedUnits: qbProductAllowedUnits,
          presentations: qbProductPresentations,
          units: qbUnits,
        })[0]?.id ?? "",
      );
    });
  }

  return (
    <Card className="border-slate-200 bg-white shadow-xs">
      <CardHeader className="px-4 py-3 pb-2">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <CardTitle className="flex items-center gap-2 font-heading text-base font-semibold">
            <PackageOpen className="size-4 text-emerald-700" />
            Nuevo ingreso
          </CardTitle>
          <label className="flex cursor-pointer items-center gap-1.5 text-xs text-slate-600">
            <input
              type="checkbox"
              checked={keepHeaderOnSave}
              onChange={(event) => setKeepHeaderOnSave(event.target.checked)}
              className="size-3.5 accent-emerald-700"
            />
            Conservar fecha, referencia y origen para carga rápida
          </label>
        </div>
      </CardHeader>
      <CardContent className="px-4 pb-4 pt-1">
        <form ref={formRef} action={formAction} className="space-y-3">
          <FormMessage state={state} />
          <div className="grid gap-2.5 sm:grid-cols-2 lg:grid-cols-4 xl:grid-cols-6">
            <div className="space-y-1">
              <Label className="text-xs">Fecha</Label>
              <Input
                name="receipt_date"
                type="date"
                value={receiptDate}
                onChange={(event) => setReceiptDate(event.target.value)}
                required
                className="h-9 rounded-lg text-sm"
                disabled={!canManage}
              />
            </div>
            <div className="space-y-1">
              <Label className="text-xs">Referencia interna</Label>
              <Input
                name="reference_code"
                value={referenceCode}
                onChange={(event) => setReferenceCode(event.target.value)}
                placeholder="Feria / factura"
                title="Código, factura o referencia para identificar este ingreso."
                className="h-9 rounded-lg text-sm"
                disabled={!canManage}
              />
            </div>
            <div className="space-y-1">
              <Label className="text-xs">Origen referencial</Label>
              <Input
                name="supplier_name"
                value={supplierName}
                onChange={(event) => setSupplierName(event.target.value)}
                placeholder="Proveedor o feria"
                title="Proveedor, feria o lugar de origen. Campo informativo; no genera cuentas por pagar."
                className="h-9 rounded-lg text-sm"
                disabled={!canManage}
              />
            </div>
            <div className="space-y-1 sm:col-span-2 lg:col-span-3 xl:col-span-3">
              <Label className="text-xs">Producto recibido</Label>
              <ProductCombobox
                options={activeQbProducts.map((product) => ({
                  id: product.id,
                  name: product.name,
                  category: product.category?.name,
                  unit: product.unit?.abbreviation,
                }))}
                name="product_id"
                value={selectedProductId}
                onValueChange={selectProduct}
                disabled={!canManage || !activeQbProducts.length}
                placeholder="Buscar por nombre o categoría"
                ariaLabel="Producto recibido"
              />
            </div>
            <div className="space-y-1 sm:col-span-2 lg:col-span-2">
              <Label className="text-xs">Unidad o presentacion de recepcion</Label>
              <NativeSelect
                name="allowed_unit_id"
                value={selectedAllowedUnitId}
                onChange={(event) => setSelectedAllowedUnitId(event.target.value)}
                disabled={!canManage || receptionOptionsLoading || !receptionUnits.length}
              >
                <option value="">Seleccionar</option>
                {receptionUnits.map((allowedUnit) => (
                  <option key={allowedUnit.id} value={allowedUnit.id}>
                    {allowedUnitLabel(allowedUnit, unitsById, presentationsById)}
                  </option>
                ))}
              </NativeSelect>
              {receptionOptionsLoading ? (
                <p className="text-xs text-muted-foreground" role="status">
                  Cargando unidades y presentaciones…
                </p>
              ) : presentationLoadError ? (
                <p className="text-xs text-rose-700" role="alert">
                  No pudimos cargar las opciones de recepción. Intenta nuevamente.
                </p>
              ) : selectedProductId && !receptionUnits.length ? (
                <p className="text-xs text-amber-700" role="status">
                  Este producto no tiene unidades o presentaciones activas permitidas para recepción.
                </p>
              ) : null}
            </div>
            <div className="space-y-1">
              <Label className="text-xs">Cantidad recibida</Label>
              <Input
                name="source_quantity"
                type="number"
                min="0.001"
                step="0.001"
                value={sourceQuantity}
                onChange={(event) => setSourceQuantity(event.target.value)}
                required
                className="h-9 rounded-lg text-sm"
                disabled={!canManage || receptionOptionsLoading || !selectedAllowedUnit}
              />
            </div>
            <div className="space-y-1">
              <Label className="text-xs">Costo unitario (Bs)</Label>
              <Input
                name="unit_cost"
                type="number"
                min="0"
                step="0.0001"
                placeholder="Opcional"
                title="Costo por la unidad o presentación seleccionada. Opcional."
                className="h-9 rounded-lg text-sm"
                disabled={!canManage}
              />
            </div>
            <input
              type="hidden"
              name="requires_classification"
              value={String(requiresClassification)}
            />
            <div className="space-y-1 sm:col-span-2 lg:col-span-2">
              <Label className="text-xs">Notas</Label>
              <Input name="notes" placeholder="Observación breve (opcional)" className="h-9 rounded-lg text-sm" disabled={!canManage} />
            </div>
          </div>

          <div className="flex flex-wrap items-center justify-between gap-2 border-t pt-2.5">
            <div className="flex flex-wrap items-center gap-3 text-xs">
              {selectedProductId && calculatedBaseQuantity > 0 ? (
                <span className="inline-flex items-center gap-1.5 rounded-lg border border-emerald-200 bg-emerald-50 px-2.5 py-1 font-semibold text-emerald-900">
                  Total: {formatNumber(calculatedBaseQuantity)} {baseUnit?.symbol ?? ""}
                  {selectedPresentation ? (
                    <span className="font-normal text-emerald-700">
                      (1 {selectedPresentation.symbol.toLocaleLowerCase("es")} = {formatNumber(selectedPresentation.conversion_factor_to_base)} {baseUnit?.symbol ?? ""})
                    </span>
                  ) : null}
                </span>
              ) : null}
              {!pending && missingFields.length ? (
                <span className="text-muted-foreground" role="status">
                  Falta: {missingFields.join(", ")}.
                </span>
              ) : null}
            </div>
            <Button
              type="submit"
              size="sm"
              disabled={
                pending
                || !canManage
                || !selectedProductId
                || !selectedAllowedUnit
                || !sourceQuantityValid
                || (requiresClassification && !selectedOutputs.length)
              }
              className="h-9 rounded-lg px-4"
            >
              <Save className="size-3.5" />
              {pending ? "Guardando..." : "Crear borrador"}
            </Button>
          </div>

          {requiresClassification ? (
            selectedOutputs.length ? (
              <Alert className="py-2">
                <Split className="size-4" />
                <AlertTitle className="text-sm">Clasificación obligatoria</AlertTitle>
                <AlertDescription className="text-xs">
                  <div className="mt-1 flex flex-wrap items-center gap-1.5">
                    <span>Distribuir 100 % en el borrador entre:</span>
                    {selectedOutputs.map((output) => (
                      <Badge key={output.id} variant="outline" className="rounded-full bg-background text-xs">
                        {productsById.get(output.output_product_id ?? "")?.name ?? output.label}
                      </Badge>
                    ))}
                  </div>
                </AlertDescription>
              </Alert>
            ) : (
              <Alert variant="destructive" className="py-2">
                <AlertTriangle className="size-4" />
                <AlertTitle className="text-sm">Configuración incompleta</AlertTitle>
                <AlertDescription className="text-xs">
                  Este producto requiere clasificación, pero todavía no tiene productos resultantes configurados.
                </AlertDescription>
              </Alert>
            )
          ) : null}
        </form>
      </CardContent>
    </Card>
  );
}

function ClassificationForm({
  line,
  outputs,
  canManage,
}: {
  line: QbMerchandiseReceiptLineWithRelations;
  outputs: QbProductClassificationOutput[];
  canManage: boolean;
}) {
  const [state, formAction, pending] = useActionState(
    saveQbMerchandiseClassificationAction,
    initialState,
  );
  useActionToast(state);

  const resultByOutputId = new Map(
    line.classification_results
      .filter((result) => result.configured_output_id)
      .map((result) => [result.configured_output_id, result]),
  );
  const [percentages, setPercentages] = useState<Record<string, string>>(() =>
    Object.fromEntries(outputs.map((output) => {
      const existing = resultByOutputId.get(output.id);
      const derived = existing
        ? Number(existing.assigned_percentage ?? (Number(existing.base_quantity) / Number(line.base_quantity)) * 100)
        : null;
      return [output.id, derived === null ? "" : String(derived)];
    })),
  );
  const percentageTotal = outputs.reduce((sum, output) => sum + Number(percentages[output.id] || 0), 0);
  const percentagesValid = outputs.length > 0
    && outputs.every((output) => {
      const value = Number(percentages[output.id]);
      return Number.isFinite(value) && value >= 0 && value <= 100;
    })
    && Math.abs(percentageTotal - 100) < 0.000001;
  const lastPositiveIndex = outputs.reduce(
    (lastIndex, output, index) => Number(percentages[output.id] || 0) > 0 ? index : lastIndex,
    -1,
  );
  const previewQuantities = outputs.map((output, index) => {
    const percentage = Number(percentages[output.id] || 0);
    const previous = outputs.slice(0, index).reduce((sum, previousOutput) => {
      const previousPercentage = Number(percentages[previousOutput.id] || 0);
      return sum + Math.round(Number(line.base_quantity) * previousPercentage * 10_000) / 1_000_000;
    }, 0);
    const receivesResidual = index === lastPositiveIndex;
    return receivesResidual && percentagesValid
      ? Math.round((Number(line.base_quantity) - previous) * 1_000_000) / 1_000_000
      : Math.round(Number(line.base_quantity) * percentage * 10_000) / 1_000_000;
  });

  return (
    <form action={formAction} className="mt-4 rounded-2xl border border-border/70 bg-slate-50/70 p-4">
      <input type="hidden" name="line_id" value={line.id} />
      <input type="hidden" name="result_count" value={outputs.length} />
      <div className="mb-3 flex flex-col gap-2 md:flex-row md:items-center md:justify-between">
        <div>
          <p className="font-medium">Distribución por porcentajes</p>
          <p className="text-sm text-muted-foreground">
            Base recibida: {formatNumber(line.base_quantity)} {line.base_unit_symbol}
          </p>
        </div>
        <Badge
          variant="outline"
          className={cn(
            "w-fit rounded-full",
            percentagesValid
              ? "border-emerald-200 bg-emerald-50 text-emerald-700"
              : "border-amber-200 bg-amber-50 text-amber-700",
          )}
        >
          Total: {formatNumber(percentageTotal)}%
        </Badge>
      </div>
      <FormMessage state={state} />
      <div className="mt-3 grid gap-3 md:grid-cols-2">
        {outputs.map((output, index) => {
          return (
            <div key={output.id} className="space-y-2 rounded-xl border border-border/60 bg-white/70 p-3">
              <input type="hidden" name={`output_id_${index}`} value={output.id} />
              <Label>{output.label}</Label>
              <Input
                name={`percentage_${index}`}
                type="number"
                min="0"
                max="100"
                step="0.0001"
                value={percentages[output.id] ?? ""}
                onChange={(event) => setPercentages((current) => ({
                  ...current,
                  [output.id]: event.target.value,
                }))}
                placeholder="Porcentaje"
                className="rounded-xl"
                disabled={!canManage}
              />
              <p className="text-xs text-muted-foreground">
                Vista previa: {formatNumber(previewQuantities[index] ?? 0)} {line.base_unit_symbol}
              </p>
            </div>
          );
        })}
      </div>
      {!outputs.length ? (
        <p className="mt-3 rounded-xl bg-amber-50 px-3 py-2 text-sm text-amber-800">
          Este producto no tiene productos resultado configurados en Productos.
        </p>
      ) : null}
      {!percentagesValid && outputs.length ? (
        <p className="mt-3 text-sm font-medium text-amber-700">Los porcentajes deben sumar exactamente 100%.</p>
      ) : null}
      <p className="mt-3 text-xs text-muted-foreground">
        No se registra merma en esta versión. El residuo decimal se asigna al último resultado para conservar exactamente la cantidad recibida.
      </p>
      <Button type="submit" disabled={pending || !canManage || !percentagesValid} className="mt-4 rounded-xl">
        <Split className="size-4" />
        {pending ? "Guardando..." : "Guardar distribución"}
      </Button>
    </form>
  );
}

function ReceiptActions({
  receipt,
  canManage,
}: {
  receipt: QbMerchandiseReceiptWithRelations;
  canManage: boolean;
}) {
  const [confirmState, confirmAction, confirmPending] = useActionState(
    confirmQbMerchandiseReceiptAction,
    initialState,
  );
  const [annulState, annulAction, annulPending] = useActionState(
    annulQbMerchandiseReceiptAction,
    initialState,
  );
  useActionToast(confirmState);
  useActionToast(annulState);

  if (receipt.status !== "borrador") return null;

  return (
    <div className="grid gap-3 border-t border-border/70 pt-4 md:grid-cols-2">
      <form action={confirmAction} className="space-y-2">
        <input type="hidden" name="id" value={receipt.id} />
        <Label>Confirmacion</Label>
        <div className="flex gap-2">
          <Input
            name="confirmation"
            placeholder="CONFIRMAR"
            className="rounded-xl"
            disabled={!canManage}
          />
          <Button type="submit" disabled={confirmPending || !canManage} className="rounded-xl">
            <CheckCircle2 className="size-4" />
            Confirmar
          </Button>
        </div>
        <FormMessage state={confirmState} />
      </form>
      <form action={annulAction} className="space-y-2">
        <input type="hidden" name="id" value={receipt.id} />
        <Label>Anular borrador</Label>
        <div className="flex gap-2">
          <Input name="reason" placeholder="Motivo" className="rounded-xl" disabled={!canManage} />
          <Button type="submit" variant="outline" disabled={annulPending || !canManage} className="rounded-xl">
            <XCircle className="size-4" />
            Anular
          </Button>
        </div>
        <FormMessage state={annulState} />
      </form>
    </div>
  );
}

function ReceiptCard({
  receipt,
  outputsByProductId,
  canManage,
}: {
  receipt: QbMerchandiseReceiptWithRelations;
  outputsByProductId: Map<string, QbProductClassificationOutput[]>;
  canManage: boolean;
}) {
  const directQuantity = receipt.lines
    .flatMap((line) => line.movements)
    .filter((movement) => movement.movement_role !== "loss")
    .reduce((sum, movement) => sum + Number(movement.movement_quantity), 0);
  const lossQuantity = receipt.lines
    .flatMap((line) => line.movements)
    .filter((movement) => movement.movement_role === "loss")
    .reduce((sum, movement) => sum + Number(movement.movement_quantity), 0);

  return (
    <Card className="border-white/60 bg-card/92 shadow-sm">
      <CardHeader className="gap-3">
        <div className="flex flex-col gap-3 md:flex-row md:items-start md:justify-between">
          <div>
            <CardTitle className="flex items-center gap-2 font-heading text-xl">
              <ClipboardCheck className="size-5" />
              Ingreso {receipt.reference_code || receipt.id.slice(0, 8)}
            </CardTitle>
            <p className="mt-1 text-sm text-muted-foreground">
              {receipt.receipt_date} {receipt.supplier_name ? `- ${receipt.supplier_name}` : ""}
            </p>
          </div>
          <StatusBadge status={receipt.status} />
        </div>
      </CardHeader>
      <CardContent className="space-y-4">
        {receipt.lines.map((line) => {
          const outputs = (outputsByProductId.get(line.product_id) ?? []).filter(
            (output) => output.is_active && output.output_type === "product",
          );
          const hasClassificationReady =
            !line.requires_classification ||
            Math.abs(
              line.classification_results.reduce(
                (sum, result) => sum + Number(result.base_quantity),
                0,
              ) - line.base_quantity,
            ) <= 0.001;

          return (
            <div key={line.id} className="rounded-2xl border border-border/70 bg-white/60 p-4">
              <div className="grid gap-3 md:grid-cols-[1.4fr_0.8fr_0.8fr_0.8fr]">
                <div>
                  <p className="font-medium">{line.product?.name ?? "Producto"}</p>
                  <p className="text-sm text-muted-foreground">{line.source_label}</p>
                </div>
                <div>
                  <p className="text-xs text-muted-foreground">Recibido</p>
                  <p className="font-medium">{formatNumber(line.source_quantity)}</p>
                </div>
                <div>
                  <p className="text-xs text-muted-foreground">Base</p>
                  <p className="font-medium">
                    {formatNumber(line.base_quantity)} {line.base_unit_symbol}
                  </p>
                </div>
                <div>
                  <p className="text-xs text-muted-foreground">Costo separado</p>
                  <p className="font-medium">{formatCurrency(line.total_cost)}</p>
                </div>
              </div>
              <div className="mt-3 flex flex-wrap gap-2">
                {line.requires_classification ? (
                  <Badge
                    variant="outline"
                    className={cn(
                      "rounded-full",
                      hasClassificationReady
                        ? "border-emerald-200 bg-emerald-50 text-emerald-700"
                        : "border-amber-200 bg-amber-50 text-amber-700",
                    )}
                  >
                    <Split className="size-3" />
                    {hasClassificationReady ? "Clasificacion lista" : "Clasificacion pendiente"}
                  </Badge>
                ) : (
                  <Badge variant="outline" className="rounded-full border-slate-200 bg-slate-50">
                    Ingreso directo
                  </Badge>
                )}
              </div>
              {line.requires_classification && receipt.status === "borrador" ? (
                <ClassificationForm line={line} outputs={outputs} canManage={canManage} />
              ) : null}
              {line.classification_results.length && receipt.status !== "borrador" ? (
                <div className="mt-4 grid gap-2 md:grid-cols-2">
                  {line.classification_results.map((result) => (
                    <div key={result.id} className="rounded-xl bg-slate-50 px-3 py-2 text-sm">
                      <span className="font-medium">
                        {result.output_type === "loss" ? "Merma" : result.label}
                      </span>
                      <span className="text-muted-foreground">
                        {" "}
                        - {formatNumber(result.base_quantity)} {line.base_unit_symbol}
                      </span>
                    </div>
                  ))}
                </div>
              ) : null}
            </div>
          );
        })}

        {receipt.status === "confirmado" ? (
          <div className="grid gap-3 rounded-2xl bg-emerald-50/70 p-4 md:grid-cols-2">
            <div>
              <p className="text-sm text-emerald-700">Entrada a inventario</p>
              <p className="font-heading text-2xl font-semibold">{formatNumber(directQuantity)}</p>
            </div>
            <div>
              <p className="text-sm text-emerald-700">Merma trazada</p>
              <p className="font-heading text-2xl font-semibold">{formatNumber(lossQuantity)}</p>
            </div>
          </div>
        ) : null}

        <ReceiptActions receipt={receipt} canManage={canManage} />
      </CardContent>
    </Card>
  );
}

function CompactReceiptRow({
  receipt,
  outputsByProductId,
  canManage,
  expanded,
  onToggle,
}: {
  receipt: QbMerchandiseReceiptWithRelations;
  outputsByProductId: Map<string, QbProductClassificationOutput[]>;
  canManage: boolean;
  expanded: boolean;
  onToggle: () => void;
}) {
  const firstLine = receipt.lines[0];
  const needsClassification = receipt.lines.some((line) => {
    if (!line.requires_classification || receipt.status !== "borrador") return false;
    const sum = line.classification_results.reduce((acc, r) => acc + Number(r.base_quantity), 0);
    return Math.abs(sum - line.base_quantity) > 0.001;
  });
  const totalCost = receipt.lines.reduce((sum, line) => sum + Number(line.total_cost ?? 0), 0);
  const productSummary = receipt.lines.length === 1
    ? firstLine?.product?.name ?? "Producto"
    : `${firstLine?.product?.name ?? "Producto"} (+${receipt.lines.length - 1})`;

  return (
    <>
      <tr className={cn("border-t text-xs hover:bg-slate-50", expanded && "bg-slate-50/70")}>
        <td className="whitespace-nowrap px-2.5 py-2 tabular-nums">{receipt.receipt_date}</td>
        <td className="px-2.5 py-2">
          <span className="block font-medium text-slate-900">{receipt.reference_code || receipt.id.slice(0, 8)}</span>
          {receipt.supplier_name ? <span className="block text-[11px] text-muted-foreground">{receipt.supplier_name}</span> : null}
        </td>
        <td className="px-2.5 py-2">
          <span className="block font-medium text-slate-900">{productSummary}</span>
          {firstLine ? <span className="block text-[11px] text-muted-foreground">{firstLine.source_label}</span> : null}
        </td>
        <td className="whitespace-nowrap px-2.5 py-2 text-right tabular-nums">
          {firstLine ? formatNumber(firstLine.source_quantity) : "—"}
        </td>
        <td className="whitespace-nowrap px-2.5 py-2 text-right tabular-nums">
          {firstLine ? `${formatNumber(firstLine.base_quantity)} ${firstLine.base_unit_symbol}` : "—"}
        </td>
        <td className="whitespace-nowrap px-2.5 py-2 text-right tabular-nums font-medium">
          {totalCost > 0 ? formatCurrency(totalCost) : "—"}
        </td>
        <td className="whitespace-nowrap px-2.5 py-2">
          <div className="flex flex-wrap items-center gap-1">
            <StatusBadge status={receipt.status} />
            {needsClassification ? (
              <Badge variant="outline" className="rounded-full border-amber-300 bg-amber-50 text-[10px] text-amber-800">
                Clasificar
              </Badge>
            ) : null}
          </div>
        </td>
        <td className="whitespace-nowrap px-2.5 py-2 text-right">
          <Button type="button" variant="outline" size="sm" onClick={onToggle} className="h-7 rounded-md px-2 text-xs">
            {expanded ? "Ocultar" : receipt.status === "borrador" ? "Gestionar" : "Detalle"}
          </Button>
        </td>
      </tr>
      {expanded ? (
        <tr className="border-t bg-slate-50/60">
          <td colSpan={8} className="p-3">
            <ReceiptCard receipt={receipt} outputsByProductId={outputsByProductId} canManage={canManage} />
          </td>
        </tr>
      ) : null}
    </>
  );
}

export function QbIngresosManagement({
  receipts,
  products,
  qbUnits,
  qbProductUnitSettings,
  qbProductPresentations,
  qbProductAllowedUnits,
  qbProductClassificationOutputs,
  qbParametrizationWarning,
  qbIngresosWarning,
  canManage,
}: QbIngresosManagementProps) {
  const [search, setSearch] = useState("");
  const [statusFilter, setStatusFilter] = useState<"all" | QbMerchandiseReceiptStatus | "clasificar">("all");
  const [dateFilter, setDateFilter] = useState("");
  const [expandedIds, setExpandedIds] = useState<Record<string, boolean>>({});

  const activeProducts = products.filter((product) => product.is_active).length;
  const draftReceipts = receipts.filter((receipt) => receipt.status === "borrador").length;
  const confirmedReceipts = receipts.filter((receipt) => receipt.status === "confirmado").length;
  const classificationPending = receipts.reduce(
    (total, receipt) =>
      total +
      receipt.lines.filter((line) => {
        if (!line.requires_classification || receipt.status !== "borrador") return false;
        const resultTotal = line.classification_results.reduce(
          (sum, result) => sum + Number(result.base_quantity),
          0,
        );
        return Math.abs(resultTotal - line.base_quantity) > 0.001;
      }).length,
    0,
  );
  const outputsByProductId = new Map<string, QbProductClassificationOutput[]>();

  qbProductClassificationOutputs
    .filter((output) => output.is_active)
    .forEach((output) => {
      const current = outputsByProductId.get(output.source_product_id) ?? [];
      current.push(output);
      outputsByProductId.set(output.source_product_id, current);
    });

  const normalizedSearch = search.trim().normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase();
  const filteredReceipts = useMemo(() => receipts.filter((receipt) => {
    if (dateFilter && receipt.receipt_date !== dateFilter) return false;
    if (statusFilter === "clasificar") {
      const pendingClass = receipt.lines.some((line) => {
        if (!line.requires_classification || receipt.status !== "borrador") return false;
        const sum = line.classification_results.reduce((acc, r) => acc + Number(r.base_quantity), 0);
        return Math.abs(sum - line.base_quantity) > 0.001;
      });
      if (!pendingClass) return false;
    } else if (statusFilter !== "all" && receipt.status !== statusFilter) {
      return false;
    }
    if (!normalizedSearch) return true;
    const haystack = [
      receipt.reference_code ?? "",
      receipt.supplier_name ?? "",
      receipt.id,
      ...receipt.lines.map((line) => `${line.product?.name ?? ""} ${line.source_label}`),
    ].join(" ").normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase();
    return haystack.includes(normalizedSearch);
  }), [receipts, statusFilter, dateFilter, normalizedSearch]);

  const canUseModule = canManage && !qbParametrizationWarning && !qbIngresosWarning;

  return (
    <section className="space-y-4">
      {qbParametrizationWarning ? (
        <Alert className="border-amber-200 bg-amber-50 text-amber-900">
          <AlertTriangle className="size-4" />
          <AlertTitle>Parametrización no disponible</AlertTitle>
          <AlertDescription>{qbParametrizationWarning}</AlertDescription>
        </Alert>
      ) : null}
      {qbIngresosWarning ? (
        <Alert className="border-amber-200 bg-amber-50 text-amber-900">
          <AlertTriangle className="size-4" />
          <AlertTitle>Ingresos no disponibles</AlertTitle>
          <AlertDescription>{qbIngresosWarning}</AlertDescription>
        </Alert>
      ) : null}
      {!canManage ? (
        <Alert>
          <AlertTriangle className="size-4" />
          <AlertTitle>Solo lectura</AlertTitle>
          <AlertDescription>Tu rol puede consultar ingresos, pero no crear ni confirmar.</AlertDescription>
        </Alert>
      ) : null}

      <div className="flex flex-wrap items-center gap-2 rounded-xl border border-slate-200 bg-white px-3 py-2 text-xs shadow-xs">
        <span className="inline-flex items-center gap-1.5 rounded-md bg-slate-100 px-2.5 py-1 font-medium text-slate-700">
          <PackageCheck className="size-3.5" /> Productos activos: <b>{activeProducts}</b>
        </span>
        <span className="inline-flex items-center gap-1.5 rounded-md bg-amber-50 px-2.5 py-1 font-medium text-amber-800">
          <ClipboardCheck className="size-3.5" /> Borradores: <b>{draftReceipts}</b>
        </span>
        <span className="inline-flex items-center gap-1.5 rounded-md bg-sky-50 px-2.5 py-1 font-medium text-sky-800">
          <Scale className="size-3.5" /> Clasificación pendiente: <b>{classificationPending}</b>
        </span>
        <span className="inline-flex items-center gap-1.5 rounded-md bg-emerald-50 px-2.5 py-1 font-medium text-emerald-800">
          <CheckCircle2 className="size-3.5" /> Confirmados: <b>{confirmedReceipts}</b>
        </span>
      </div>

      <CreateReceiptForm
        products={products}
        qbProductUnitSettings={qbProductUnitSettings}
        qbProductAllowedUnits={qbProductAllowedUnits}
        qbProductPresentations={qbProductPresentations}
        qbProductClassificationOutputs={qbProductClassificationOutputs}
        qbUnits={qbUnits}
        presentationLoadError={Boolean(qbParametrizationWarning)}
        canManage={canUseModule}
      />

      <div className="rounded-xl border border-slate-200 bg-white p-3 shadow-xs">
        <div className="mb-3 flex flex-wrap items-center gap-2">
          <Input
            value={search}
            onChange={(event) => setSearch(event.target.value)}
            placeholder="Buscar producto, referencia u origen…"
            aria-label="Buscar ingresos"
            className="h-9 max-w-xs rounded-lg text-sm"
          />
          <select
            aria-label="Filtrar ingresos por estado"
            value={statusFilter}
            onChange={(event) => setStatusFilter(event.target.value as typeof statusFilter)}
            className="h-9 rounded-lg border bg-white px-2.5 text-sm"
          >
            <option value="all">Todos los estados</option>
            <option value="borrador">Borradores</option>
            <option value="clasificar">Clasificación pendiente</option>
            <option value="confirmado">Confirmados</option>
            <option value="anulado">Anulados</option>
          </select>
          <Input
            type="date"
            aria-label="Filtrar ingresos por fecha"
            value={dateFilter}
            onChange={(event) => setDateFilter(event.target.value)}
            className="h-9 w-auto rounded-lg text-sm"
          />
          {(search || statusFilter !== "all" || dateFilter) ? (
            <Button
              type="button"
              variant="ghost"
              size="sm"
              className="h-8 text-xs"
              onClick={() => { setSearch(""); setStatusFilter("all"); setDateFilter(""); }}
            >
              Limpiar
            </Button>
          ) : null}
          <span className="ml-auto text-xs text-muted-foreground">
            {filteredReceipts.length} de {receipts.length} registros
          </span>
        </div>

        {filteredReceipts.length ? (
          <div className="overflow-x-auto rounded-lg border">
            <table className="w-full min-w-[780px] border-collapse text-sm">
              <thead className="bg-slate-100 text-left text-[11px] uppercase text-slate-700">
                <tr>
                  <th className="px-2.5 py-2">Fecha</th>
                  <th className="px-2.5 py-2">Referencia / Origen</th>
                  <th className="px-2.5 py-2">Producto</th>
                  <th className="px-2.5 py-2 text-right">Recibido</th>
                  <th className="px-2.5 py-2 text-right">Base</th>
                  <th className="px-2.5 py-2 text-right">Costo</th>
                  <th className="px-2.5 py-2">Estado</th>
                  <th className="px-2.5 py-2 text-right">Acción</th>
                </tr>
              </thead>
              <tbody>
                {filteredReceipts.map((receipt) => (
                  <CompactReceiptRow
                    key={receipt.id}
                    receipt={receipt}
                    outputsByProductId={outputsByProductId}
                    canManage={canUseModule}
                    expanded={Boolean(expandedIds[receipt.id])}
                    onToggle={() => setExpandedIds((current) => ({ ...current, [receipt.id]: !current[receipt.id] }))}
                  />
                ))}
              </tbody>
            </table>
          </div>
        ) : (
          <div className="flex flex-col items-center justify-center gap-2 py-10 text-center">
            <PackageOpen className="size-7 text-muted-foreground" />
            <p className="text-sm font-medium">
              {receipts.length ? "No hay ingresos que coincidan con esos filtros" : "Aún no hay ingresos registrados"}
            </p>
            {!receipts.length ? (
              <p className="text-xs text-muted-foreground">
                Crea el primer borrador para registrar una recepción de mercadería.
              </p>
            ) : null}
          </div>
        )}
      </div>
    </section>
  );
}
