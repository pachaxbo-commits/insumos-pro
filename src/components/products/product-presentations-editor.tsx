"use client";

import { useActionState, useState } from "react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { useActionToast } from "@/hooks/use-action-toast";
import { createQbProductAllowedUnitAction, updateQbProductAllowedUnitAction, saveProductPresentationAction, savePresentationTariffAction } from "@/lib/products/actions";
import { evaluateOrderUnitCompatibility } from "@/lib/units/compatibility";
import type { QbProductAllowedUnit, QbProductPresentation, QbUnit, QbUnitDimension } from "@/types/products";

const number = new Intl.NumberFormat("es-BO", { maximumFractionDigits: 6 });

function PresentationForm({
  productId,
  unit,
  presentation,
}: {
  productId: string;
  unit: QbUnit;
  presentation?: QbProductPresentation;
}) {
  const [state, action, pending] = useActionState(saveProductPresentationAction, { success: false });
  useActionToast(state);
  const [symbol, setSymbol] = useState(presentation?.symbol ?? "");
  const [factor, setFactor] = useState(String(presentation?.conversion_factor_to_base ?? ""));
  const [count, setCount] = useState("2");
  const [active, setActive] = useState(presentation?.is_active ?? true);
  const [purchase, setPurchase] = useState(presentation?.allow_purchase ?? false);
  const [order, setOrder] = useState(presentation?.allow_order ?? true);
  const [sale, setSale] = useState(presentation?.allow_sale ?? false);
  const label = symbol.trim().toUpperCase();
  const quantity = Number(factor);
  const preview = Number(count) * quantity;
  const previewLabel = Number(count) === 1 ? label : ({ CAJA: "CAJAS", SACO: "SACOS", UNIDAD: "UNIDADES" }[label] ?? "× " + label);
  const valid = label && quantity > 0 && (!active || purchase || order || sale);

  if (presentation && presentation.base_unit_id !== unit.id) {
    return <p className="text-sm text-amber-800">La unidad física requiere revisión en Configuración avanzada.</p>;
  }

  return (
    <form action={action} className="space-y-3 border-t pt-3">
      <input type="hidden" name="product_id" value={productId} />
      {presentation && <>
        <input type="hidden" name="id" value={presentation.id} />
        <input type="hidden" name="expected_updated_at" value={presentation.updated_at} />
      </>}
      <div className="grid gap-3 sm:grid-cols-2">
        <label className="grid gap-1 text-sm">Nombre comercial
          <Input name="name" required maxLength={100} defaultValue={presentation?.name} placeholder="Caja de tomate" />
        </label>
        <label className="grid gap-1 text-sm">Nombre corto para pedidos
          <Input name="symbol" required maxLength={24} value={symbol} onChange={(event) => setSymbol(event.target.value)} placeholder="CAJA" />
        </label>
        <label className="grid gap-1 text-sm">Cantidad fija por presentación ({unit.symbol})
          <Input name="quantity" type="number" min="0.000001" max="999999999" step="0.000001" required
            value={factor} onChange={(event) => setFactor(event.target.value)} />
        </label>
        <label className="grid gap-1 text-sm">Presentaciones para la vista previa
          <Input type="number" min="0.001" step="any" value={count} onChange={(event) => setCount(event.target.value)} />
        </label>
      </div>
      {label && quantity > 0 && (
        <p className="rounded-lg bg-muted px-3 py-2 text-sm" aria-live="polite">
          <strong>1 {label} = {number.format(quantity)} {unit.symbol}</strong>
          {preview > 0 && Number.isFinite(preview) && (
            <span className="block">
              {number.format(Number(count))} {previewLabel} {Number(count) === 1 ? "descontará" : "descontarán"} {number.format(preview)} {unit.symbol} al confirmar una entrega íntegra de bodega.
            </span>
          )}
        </p>
      )}
      <fieldset className="flex flex-wrap gap-x-4 gap-y-2 text-sm">
        <legend className="mb-1 font-medium">Se usa en</legend>
        <label><input type="checkbox" name="purchase" checked={purchase} onChange={(event) => setPurchase(event.target.checked)} /> Compras</label>
        <label><input type="checkbox" name="order" checked={order} onChange={(event) => setOrder(event.target.checked)} /> Pedidos</label>
        <label><input type="checkbox" name="sale" checked={sale} onChange={(event) => setSale(event.target.checked)} /> Ventas</label>
      </fieldset>
      <label className="block text-sm">
        <input type="checkbox" name="active" checked={active} onChange={(event) => setActive(event.target.checked)} /> Presentación activa
      </label>
      {state.message && <p role="status" className="text-sm">{state.message}</p>}
      <Button type="submit" disabled={pending || !valid}>{pending ? "Guardando…" : "Guardar presentación"}</Button>
    </form>
  );
}

export function ProductPresentationsEditor({
  productId,
  unit,
  presentations,
  units,
  dimensions,
  controlsActualWeight,
  allowedUnits,
}: {
  productId: string;
  unit: QbUnit | undefined;
  presentations: QbProductPresentation[];
  units: QbUnit[];
  dimensions: QbUnitDimension[];
  controlsActualWeight: boolean;
  allowedUnits: QbProductAllowedUnit[];
}) {
  const dimensionsById = new Map(dimensions.map((dimension) => [dimension.id, dimension.code]));
  const variableUnits = units.filter((sourceUnit) => evaluateOrderUnitCompatibility({
    sourceUnit, baseUnit: unit, controlsActualWeight, allUnits: units, dimensionsById,
  }).mode === "deferred_weight");
  const variableOptions = allowedUnits.filter((allowed) => allowed.usage_context === "pedido"
    && variableUnits.some((candidate) => candidate.id === allowed.unit_id));
  const newVariableUnits = variableUnits.filter((candidate) => !variableOptions.some((allowed) => allowed.unit_id === candidate.id));
  return (
    <section className="space-y-3 rounded-xl border p-4">
      <h3 className="font-semibold">Presentaciones</h3>
      <p className="text-sm text-muted-foreground">Agrega cajas, sacos u otros empaques para este producto. El inventario se registra en {unit?.symbol ?? "la unidad física del producto"}.</p>
      {!unit ? <p className="text-sm">Guarda una unidad de inventario para configurar presentaciones.</p> : (
        <>
          {presentations.map((presentation) => (
            <details key={presentation.id} className="rounded-lg border p-3">
              <summary className="cursor-pointer text-sm font-medium">
                {presentation.name} · 1 {presentation.symbol} = {number.format(presentation.conversion_factor_to_base)} {presentation.base_unit_id === unit.id ? unit.symbol : ""}
                {!presentation.is_active && " · Inactiva"}
              </summary>
              <PresentationForm key={presentation.updated_at} productId={productId} unit={unit} presentation={presentation} />
            </details>
          ))}
          <details className="rounded-lg border p-3">
            <summary className="cursor-pointer text-sm font-medium">Agregar presentación de cantidad fija</summary>
            <PresentationForm productId={productId} unit={unit} />
          </details>
          {variableOptions.map((allowed) => (
            <details key={allowed.id} className="rounded-lg border p-3">
              <summary className="cursor-pointer text-sm font-medium">
                {units.find((candidate) => candidate.id === allowed.unit_id)?.symbol} · Peso variable
                {!allowed.is_active && " · Inactiva"}
              </summary>
              <VariablePresentationForm productId={productId} units={variableUnits} allowed={allowed} />
            </details>
          ))}
          <details className="rounded-lg border p-3">
            <summary className="cursor-pointer text-sm font-medium">Agregar presentación de peso variable</summary>
            {newVariableUnits.length ? <VariablePresentationForm productId={productId} units={newVariableUnits} />
              : <p className="mt-2 text-sm text-muted-foreground">Para pedidos por peso variable, el inventario debe medirse en peso, el control de peso real debe estar activo y debe haber una unidad comercial disponible en Configuración avanzada.</p>}
          </details>
        </>
      )}
    </section>
  );
}


function VariablePresentationForm({
  productId, units, allowed,
}: {
  productId: string;
  units: QbUnit[];
  allowed?: QbProductAllowedUnit;
}) {
  const [state, action, pending] = useActionState(
    allowed ? updateQbProductAllowedUnitAction : createQbProductAllowedUnitAction,
    { success: false },
  );
  const [active, setActive] = useState(allowed?.is_active ?? true);
  useActionToast(state);
  return (
    <form action={action} className="mt-3 space-y-3 border-t pt-3">
      <p className="text-sm text-muted-foreground">El repartidor registra el peso real. Esta opción se habilita para pedidos.</p>
      <input type="hidden" name="product_id" value={productId} />
      <input type="hidden" name="usage_context" value="pedido" />
      <input type="hidden" name="is_active" value={String(active)} />
      <input type="hidden" name="is_default" value={String(allowed?.is_default ?? false)} />
      <input type="hidden" name="quantity_step" value={allowed?.quantity_step ?? ""} />
      <input type="hidden" name="min_quantity" value={allowed?.min_quantity ?? ""} />
      <input type="hidden" name="sort_order" value={allowed?.sort_order ?? 0} />
      <input type="hidden" name="notes" value={allowed?.notes ?? ""} />
      {allowed ? (
        <>
          <input type="hidden" name="id" value={allowed.id} />
          <input type="hidden" name="unit_id" value={allowed.unit_id ?? ""} />
        </>
      ) : (
        <label className="grid gap-1 text-sm">Unidad comercial
          <select name="unit_id" required defaultValue="" className="h-10 rounded-md border bg-background px-3">
            <option value="" disabled>Seleccionar</option>
            {units.map((unit) => <option key={unit.id} value={unit.id}>{unit.name} ({unit.symbol})</option>)}
          </select>
        </label>
      )}
      <label className="block text-sm"><input type="checkbox" checked={active} onChange={(event) => setActive(event.target.checked)} /> Presentación activa</label>
      {state.message && <p role="status" className="text-sm">{state.message}</p>}
      <Button disabled={pending}>{pending ? "Guardando…" : "Guardar presentación"}</Button>
    </form>
  );
}

export function PresentationTariffForm({ presentation, amount }: {
  presentation: QbProductPresentation;
  amount: number | null;
}) {
  const [state, action, pending] = useActionState(savePresentationTariffAction, { success: false });
  useActionToast(state);
  return (
    <form action={action} className="space-y-2 rounded-xl border p-4">
      <input type="hidden" name="presentation_id" value={presentation.id} />
      <label className="grid gap-1 text-sm">Tarifa por {presentation.symbol} (Bs)
        <Input name="amount" type="number" step="0.0001" min="0.0001" max="9999999999.9999"
          key={amount} defaultValue={amount ?? ""} placeholder="Tarifa pendiente" />
      </label>
      <p className="text-xs text-muted-foreground">Se aplica a nuevos pedidos. Deja el precio vacío para retirar la tarifa del catálogo.</p>
      {state.message && <p role="status" className="text-sm">{state.message}</p>}
      <Button variant="outline" disabled={pending}>{pending ? "Guardando…" : "Guardar tarifa"}</Button>
    </form>
  );
}
