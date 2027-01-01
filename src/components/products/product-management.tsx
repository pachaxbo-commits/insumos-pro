"use client";

import { ProductPresentationsEditor, PresentationTariffForm } from "@/components/products/product-presentations-editor";
import type { ChangeEventHandler, ReactNode } from "react";
import { useActionState, useState } from "react";
import Link from "next/link";
import Image from "next/image";
import {
  Archive,
  Boxes,
  Edit3,
  Eye,
  Plus,
  Ruler,
  Save,
  Tags,
  History,
  ArrowRightLeft,
  Trash2,
} from "lucide-react";

import {
  createCategoryAction,
  createProductAction,
  createUnitAction,
  deactivateProductAction,
  deleteCategoryAction,
  deleteProductPermanentlyAction,
  retryDeletedProductImageCleanupAction,
  updateCatalogVisibilityAction,
  updateCategoryAction,
  updateProductAction,
  updateUnitAction,
} from "@/lib/products/actions";
import type { PendingProductImageCleanup } from "@/lib/products/data";
import { createInventoryMovementAction } from "@/lib/inventory/actions";
import { ProductFiltersBar } from "@/components/products/product-filters-bar";
import { LazyProductClassificationConfiguration } from "@/components/products/lazy-product-classification-configuration";
import { ProductAmountModeControl } from "@/components/products/product-amount-mode-control";
import { ProductPricingEditor } from "@/components/products/product-pricing-editor";
import { formatNumber } from "@/lib/format";
import { cn } from "@/lib/utils";
import { useActionToast } from "@/hooks/use-action-toast";
import type {
  ProductCategory,
  ProductFilters,
  ProductWithRelations,
  QbProductUnitSettings,
  QbProductPresentation,
  QbProductAllowedUnit,
  QbUnitDimension,
  QbUnit,
  UnitOfMeasure,
} from "@/types/products";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { Textarea } from "@/components/ui/textarea";

type ActionState = {
  success: boolean;
  message?: string;
  auditId?: string;
};

type ProductManagementProps = {
  products: ProductWithRelations[];
  categories: ProductCategory[];
  units: UnitOfMeasure[];
  productIdsWithMovements: string[];
  movementHistory: Record<string, Array<{
    id: string; movement_type: string; quantity: number; stock_before: number;
    stock_after: number; reason: string; created_at: string;
    created_by: string | null; created_by_name: string | null;
  }>>;
  filters: ProductFilters;
  qbUnits: QbUnit[];
  qbProductUnitSettings: QbProductUnitSettings[];
  qbProductPresentations: QbProductPresentation[];
  qbProductAllowedUnits: QbProductAllowedUnit[];
  qbUnitDimensions: QbUnitDimension[];
  presentationTariffs: Record<string, number> | null;
  qbParametrizationWarning?: string;
  canManage: boolean;
  canManagePrice: boolean;
  pendingImageCleanups: PendingProductImageCleanup[];
  strictStockControl: boolean;
  pagination: {
    page: number;
    pageSize: number;
    total: number;
    totalPages: number;
  };
  summary: {
    activeProducts: number;
    lowStockProducts: number;
    publicProducts: number;
  };
};

const initialState: ActionState = { success: false };

function isCurrencyQuantityUnit(symbol: string) {
  return ["BS", "BOB"].includes(
    symbol.trim().toUpperCase().replaceAll(".", ""),
  );
}

function productPageHref(filters: ProductFilters, page: number) {
  const params = new URLSearchParams();
  if (filters.q?.trim()) params.set("q", filters.q.trim());
  if (filters.category && filters.category !== "all") {
    params.set("category", filters.category);
  }
  if (filters.status && filters.status !== "all")
    params.set("status", filters.status);
  if (filters.stock && filters.stock !== "all")
    params.set("stock", filters.stock);
  if (page > 1) params.set("page", String(page));
  const query = params.toString();
  return query ? `/productos?${query}` : "/productos";
}

function StatusBadge({ active }: { active: boolean }) {
  return (
    <Badge
      variant="outline"
      className={cn(
        "rounded-full",
        active
          ? "border-emerald-200 bg-emerald-50 text-emerald-700"
          : "border-slate-200 bg-slate-100 text-slate-600",
      )}
    >
      {active ? "Activo" : "Inactivo"}
    </Badge>
  );
}

function StockBadge({
  product,
  strictStockControl,
}: {
  product: ProductWithRelations;
  strictStockControl: boolean;
}) {
  if (product.stock_status === "pendiente_regularizacion") {
    return (
      <Badge
        variant="outline"
        className="rounded-full border-violet-200 bg-violet-50 text-violet-700"
      >
        {strictStockControl
          ? "Pendiente de regularización"
          : "Saldo provisional"}
      </Badge>
    );
  }

  if (product.stock_status === "sin_stock") {
    return (
      <Badge
        variant="outline"
        className="rounded-full border-rose-200 bg-rose-50 text-rose-700"
      >
        Sin stock
      </Badge>
    );
  }

  if (product.stock_status === "stock_bajo") {
    return (
      <Badge
        variant="outline"
        className="rounded-full border-amber-200 bg-amber-50 text-amber-700"
      >
        Stock bajo
      </Badge>
    );
  }

  return (
    <Badge
      variant="outline"
      className="rounded-full border-slate-200 bg-slate-50 text-slate-600"
    >
      Stock ok
    </Badge>
  );
}

function FormMessage({ state }: { state: ActionState }) {
  if (!state.message) return null;

  return (
    <p
      className={cn(
        "rounded-xl px-3 py-2 text-sm",
        state.success
          ? "bg-emerald-50 text-emerald-700"
          : "bg-rose-50 text-rose-700",
      )}
    >
      {state.message}
    </p>
  );
}

export function StockAdjustmentDialog({
  product,
  history,
  canManage,
  compact = false,
  physicalBalances = [],
  originalUnitSymbol = "Unidad original",
}: {
  product: Pick<ProductWithRelations, "id" | "name" | "stock_current">;
  history: Array<{ id: string; movement_type: string; quantity: number; stock_before: number; stock_after: number; reason: string; created_at: string; created_by: string | null; created_by_name: string | null }>;
  canManage: boolean;
  compact?: boolean;
  physicalBalances?: Array<{ unitId: string; unitSymbol: string; quantity: number }>;
  originalUnitSymbol?: string;
}) {
  const [state, formAction, pending] = useActionState(createInventoryMovementAction, initialState);
  const [mode, setMode] = useState<"merma" | "salida" | "reset_zero" | "entrada" | "ajuste">("merma");
  const [quantity, setQuantity] = useState("");
  const [reason, setReason] = useState("");
  const [physicalUnit, setPhysicalUnit] = useState("");
  const [operationKey, setOperationKey] = useState("");
  const selectedBalance = physicalBalances.find((b) => b.unitId === physicalUnit);
  const activeUnitSymbol = selectedBalance?.unitSymbol ?? originalUnitSymbol;
  const current = selectedBalance?.quantity ?? Number(product.stock_current ?? 0);
  const isResetZero = mode === "reset_zero";
  const movementType = isResetZero ? "ajuste" : mode;
  const numericQty = isResetZero ? 0 : (quantity.trim() === "" ? Number.NaN : Number(quantity));
  const hasValidQty = isResetZero
    ? current > 0
    : Number.isFinite(numericQty) && (movementType === "ajuste" ? numericQty >= 0 : numericQty > 0);
  const amount = Number.isFinite(numericQty) ? numericQty : 0;
  const result = movementType === "ajuste"
    ? (isResetZero ? 0 : amount)
    : movementType === "salida" || movementType === "merma"
      ? current - amount
      : current + amount;
  const delta = result - current;
  const reasonValid = reason.trim().length >= 3;
  const cannotSubmit = pending || !hasValidQty || result < 0 || !reasonValid || (movementType === "ajuste" && Math.abs(delta) < 1e-9);
  const modePlaceholder =
    mode === "merma"
      ? "Ej.: productos dañados o vencidos"
      : mode === "salida"
        ? "Ej.: retiro manual o consumo interno"
        : isResetZero
          ? "Ej.: inventario físico real en cero"
          : mode === "entrada"
            ? "Ej.: ingreso por regularización"
            : "Ej.: corrección según conteo físico";

  if (!canManage) return null;
  return (
    <Dialog onOpenChange={(open) => {
      if (open) {
        setOperationKey(crypto.randomUUID());
        setQuantity("");
        setReason("");
      }
    }}>
      <DialogTrigger asChild>
        {compact ? (
          <Button
            type="button"
            variant="outline"
            size="sm"
            className="h-9 gap-1 rounded-lg px-2 text-xs text-slate-700 hover:border-emerald-600 hover:bg-emerald-50 hover:text-emerald-800 focus-visible:ring-2 focus-visible:ring-emerald-600 touch-manipulation"
            title="Administrar stock, mermas o restablecer a cero"
            aria-label={`Ajustar stock de ${product.name}`}
          >
            <ArrowRightLeft className="size-3.5" />
            <span className="hidden xl:inline">Gestionar</span>
          </Button>
        ) : (
          <Button variant="outline" size="sm" className="rounded-lg">
            <ArrowRightLeft className="size-3.5" /> Ajustar stock
          </Button>
        )}
      </DialogTrigger>
      <DialogContent className="max-h-[92vh] overflow-y-auto sm:max-w-xl">
        <DialogHeader>
          <DialogTitle>Administrar existencias · {product.name}</DialogTitle>
          <DialogDescription>
            Registra mermas parciales, reducciones manuales, ingresos o restablecimiento a cero. Todo queda auditado en Kardex e historial sin eliminar el producto.
          </DialogDescription>
        </DialogHeader>
        <form action={formAction} className="space-y-4">
          <input type="hidden" name="product_id" value={product.id} />
          <input type="hidden" name="physical_unit_id" value={physicalUnit} />
          <input type="hidden" name="expected_stock" value={current} />
          <input type="hidden" name="operation_key" value={operationKey} />
          <input type="hidden" name="movement_type" value={movementType} />
          {isResetZero ? <input type="hidden" name="quantity" value="0" /> : null}
          <FormMessage state={state} />

          {physicalBalances.length > 0 ? (
            <label className="grid gap-1.5 text-sm font-medium">
              Unidad del saldo
              <select
                aria-label="Unidad del saldo"
                value={physicalUnit}
                onChange={(event) => {
                  setPhysicalUnit(event.target.value);
                  setOperationKey(crypto.randomUUID());
                }}
                className="h-10 rounded-xl border bg-white px-3 text-sm font-normal"
              >
                <option value="">{originalUnitSymbol} · Saldo actual: {formatNumber(Number(product.stock_current ?? 0))}</option>
                {physicalBalances.map((b) => (
                  <option key={b.unitId} value={b.unitId}>
                    {b.unitSymbol} · Saldo actual: {formatNumber(b.quantity)}
                  </option>
                ))}
              </select>
            </label>
          ) : null}

          <div className="grid gap-4 sm:grid-cols-2">
            <div className="space-y-1.5">
              <Label htmlFor={`stock-mode-${product.id}`}>Acción</Label>
              <select
                id={`stock-mode-${product.id}`}
                aria-label="Tipo de movimiento"
                value={mode}
                onChange={(e) => {
                  setMode(e.target.value as typeof mode);
                  setQuantity("");
                  setOperationKey(crypto.randomUUID());
                }}
                className="flex h-10 w-full rounded-xl border bg-white px-3 text-sm"
              >
                <option value="merma">Registrar merma parcial</option>
                <option value="salida">Reducir stock manualmente</option>
                <option value="reset_zero" disabled={current <= 0}>Restablecer saldo a cero (0)</option>
                <option value="ajuste">Corrección por conteo físico</option>
                <option value="entrada">Ingreso de inventario</option>
              </select>
            </div>

            {!isResetZero ? (
              <div className="space-y-1.5">
                <Label htmlFor={`stock-qty-${product.id}`}>
                  {movementType === "ajuste"
                    ? `Stock contado (${activeUnitSymbol})`
                    : mode === "merma"
                      ? `Cantidad en merma (${activeUnitSymbol})`
                      : `Cantidad (${activeUnitSymbol})`}
                </Label>
                <Input
                  id={`stock-qty-${product.id}`}
                  name="quantity"
                  type="number"
                  min={movementType === "ajuste" ? "0" : "0.000001"}
                  max={mode === "merma" || mode === "salida" ? String(Math.max(current, 0)) : undefined}
                  step="0.000001"
                  value={quantity}
                  onChange={(e) => {
                    setQuantity(e.target.value);
                    setOperationKey(crypto.randomUUID());
                  }}
                  required
                  className="rounded-xl"
                />
              </div>
            ) : (
              <div className="flex flex-col justify-end rounded-xl border border-amber-200 bg-amber-50 px-3 py-2 text-xs text-amber-900">
                <span className="font-semibold">Salida auditada a cero</span>
                <span>Se descontarán {formatNumber(current)} {activeUnitSymbol} respetando lotes FIFO.</span>
              </div>
            )}
          </div>

          {result > current ? (
            <label className="grid gap-1.5 text-sm font-medium">
              Costo unitario por {activeUnitSymbol} (opcional)
              <Input
                name="unit_cost"
                aria-label="Costo del ajuste"
                onChange={() => setOperationKey(crypto.randomUUID())}
                type="number"
                min="0"
                step="0.00000001"
                placeholder="Sin costo conocido"
                className="rounded-xl"
              />
            </label>
          ) : null}

          <div className="grid grid-cols-3 gap-2 rounded-xl border bg-slate-50 p-3 text-sm">
            <div>
              <p className="text-xs text-muted-foreground">Saldo anterior</p>
              <p className="font-semibold tabular-nums">{formatNumber(current)} <span className="text-xs font-normal">{activeUnitSymbol}</span></p>
            </div>
            <div>
              <p className="text-xs text-muted-foreground">Variación</p>
              <p className={cn("font-semibold tabular-nums", delta < 0 ? "text-amber-800" : delta > 0 ? "text-emerald-700" : "text-slate-500")}>
                {delta > 0 ? "+" : ""}{formatNumber(delta)}
              </p>
            </div>
            <div>
              <p className="text-xs text-muted-foreground">Saldo resultante</p>
              <p className={cn("font-semibold tabular-nums", result < 0 ? "text-rose-600" : result === 0 ? "text-amber-800" : "text-emerald-700")}>
                {formatNumber(result)} <span className="text-xs font-normal">{activeUnitSymbol}</span>
              </p>
            </div>
          </div>
          {result < 0 ? (
            <p role="alert" className="text-xs font-medium text-rose-700">
              No se permiten saldos negativos. Reduce la cantidad a un máximo de {formatNumber(current)} {activeUnitSymbol}.
            </p>
          ) : null}

          <div className="space-y-1.5">
            <Label htmlFor={`stock-reason-${product.id}`}>Motivo obligatorio *</Label>
            <Input
              id={`stock-reason-${product.id}`}
              name="reason"
              value={reason}
              onChange={(e) => {
                setReason(e.target.value);
                setOperationKey(crypto.randomUUID());
              }}
              minLength={3}
              maxLength={500}
              required
              placeholder={modePlaceholder}
              className="rounded-xl"
            />
            {!reasonValid && reason.length > 0 ? (
              <p className="text-xs text-rose-700">Escribe al menos 3 caracteres explicando el motivo.</p>
            ) : null}
          </div>

          <div className="space-y-1.5">
            <Label htmlFor={`stock-notes-${product.id}`}>Notas adicionales (opcional)</Label>
            <Textarea
              id={`stock-notes-${product.id}`}
              name="notes"
              onChange={() => setOperationKey(crypto.randomUUID())}
              placeholder="Detalle adicional, referencia o autorización"
              rows={2}
              className="rounded-xl"
            />
          </div>

          <DialogFooter>
            <Button type="submit" disabled={cannotSubmit} className="rounded-xl">
              {pending
                ? "Guardando..."
                : isResetZero
                  ? `Restablecer ${activeUnitSymbol} a 0`
                  : mode === "merma"
                    ? "Confirmar merma"
                    : "Confirmar movimiento"}
            </Button>
          </DialogFooter>
        </form>
        <div className="border-t pt-4">
          <p className="mb-2 flex items-center gap-2 text-sm font-medium">
            <History className="size-4" /> Historial reciente
          </p>
          {history.length ? (
            <div className="space-y-2 text-xs">
              {history.map((movement) => (
                <div key={movement.id} className="rounded-lg border px-3 py-2">
                  <div className="flex items-center justify-between">
                    <span className="font-medium">{movement.movement_type} · {movement.reason}</span>
                    <span className="text-muted-foreground">{formatNumber(movement.stock_before)} → {formatNumber(movement.stock_after)}</span>
                  </div>
                  <div className="mt-1 text-muted-foreground">
                    {new Intl.DateTimeFormat("es-BO", { dateStyle: "short", timeStyle: "short" }).format(new Date(movement.created_at))} · {movement.created_by_name ?? "Usuario no disponible"}
                  </div>
                </div>
              ))}
            </div>
          ) : (
            <p className="text-xs text-muted-foreground">Todavía no hay movimientos registrados.</p>
          )}
        </div>
      </DialogContent>
    </Dialog>
  );
}

function NativeSelect({
  name,
  defaultValue,
  children,
  disabled,
  onChange,
  originalValue,
}: {
  name?: string;
  defaultValue?: string;
  children: ReactNode;
  disabled?: boolean;
  onChange?: ChangeEventHandler<HTMLSelectElement>;
  originalValue?: string;
}) {
  return (
    <select
      name={name}
      defaultValue={defaultValue}
      disabled={disabled}
      onChange={onChange}
      data-original-value={originalValue}
      className="flex h-10 w-full rounded-xl border border-input bg-white/70 px-3 text-sm outline-none transition-colors focus-visible:border-ring focus-visible:ring-3 focus-visible:ring-ring/30 disabled:cursor-not-allowed disabled:opacity-60"
    >
      {children}
    </select>
  );
}

function CatalogVisibilityForm({ settings }: { settings: QbProductUnitSettings }) {
  const [state, action, pending] = useActionState(updateCatalogVisibilityAction, { success: false });
  return (
    <form action={action} className="flex flex-wrap items-center gap-2">
      <input type="hidden" name="product_id" value={settings.product_id} />
      <label>Visibilidad en catálogo de pedidos
        <select name="visibility" className="ml-2 rounded border p-1"
          defaultValue={settings.is_visible_in_qb_catalog ? "visible" : "hidden"}>
          <option value="visible">Visible</option>
          <option value="hidden">Oculto</option>
        </select>
      </label>
      <Button type="submit" variant="outline" disabled={pending}>Guardar visibilidad</Button>
      <span role="status">{state.message}</span>
    </form>
  );
}

function ProductForm({
  product,
  categories,
  qbUnits,
  qbSettings,
  unitLocked = false,
  mode,
}: {
  product?: ProductWithRelations;
  categories: ProductCategory[];
  qbUnits: QbUnit[];
  qbSettings?: QbProductUnitSettings;
  unitLocked?: boolean;
  mode: "create" | "edit";
}) {
  const [state, formAction, pending] = useActionState(
    mode === "create" ? createProductAction : updateProductAction,
    initialState,
  );
  useActionToast(state);
  const baseUnitId = qbSettings?.base_unit_id ?? "";
  const inventoryUnitId =
    qbSettings?.base_inventory_unit_id ??
    qbSettings?.inventory_unit_id ??
    baseUnitId;
  const priceUnitId = qbSettings?.base_price_unit_id ?? baseUnitId;
  const configuredUnitIds = new Set([baseUnitId, inventoryUnitId, priceUnitId]);
  const availableQbUnits = qbUnits.filter(
    (unit) => (unit.is_active && !unit.code.startsWith("commercial_")) || configuredUnitIds.has(unit.id),
  );

  const confirmUnitChange: ChangeEventHandler<HTMLSelectElement> = (event) => {
    const originalValue = event.currentTarget.dataset.originalValue ?? "";
    if (
      mode === "edit" &&
      originalValue &&
      event.currentTarget.value !== originalValue &&
      !window.confirm(
        "¿Confirmas el cambio de unidad base para este producto sin movimientos?",
      )
    ) {
      event.currentTarget.value = originalValue;
    }
  };

  return (
    <form
      action={formAction}
      encType="multipart/form-data"
      className="space-y-4"
    >
      {product ? <input type="hidden" name="id" value={product.id} /> : null}
      <FormMessage state={state} />

      <div className="grid gap-4 md:grid-cols-2">
        <div className="md:col-span-2 border-b border-border/60 pb-2 pt-1">
          <p className="text-sm font-semibold">Datos del producto</p>
          <p className="text-xs text-muted-foreground">Identidad, categoría y estado del producto.</p>
        </div>
        <div className="space-y-2 md:col-span-2">
          <Label htmlFor={`${mode}-name`}>Nombre</Label>
          <Input
            id={`${mode}-name`}
            name="name"
            defaultValue={product?.name}
            placeholder="Tomate perita"
            required
            className="rounded-xl"
          />
        </div>

        <div className="space-y-2">
          <Label>Estado</Label>
          <NativeSelect
            name="is_active"
            defaultValue={String(product?.is_active ?? true)}
          >
            <option value="true">Activo</option>
            <option value="false">Inactivo</option>
          </NativeSelect>
        </div>

        <div className="space-y-2">
          <Label>Categoria</Label>
          <NativeSelect
            name="category_id"
            defaultValue={product?.category_id ?? ""}
          >
            <option value="">Sin categoría</option>
            {categories
              .filter(
                (category) =>
                  category.is_active || category.id === product?.category_id,
              )
              .map((category) => (
                <option key={category.id} value={category.id}>
                  {category.name}
                </option>
              ))}
          </NativeSelect>
        </div>

        {mode === "create" ? (
          <div className="space-y-2 md:col-span-2">
            <Label>Permitir pedidos por importe en Bs</Label>
            <label className="flex items-start gap-3 rounded-xl border bg-muted/25 p-3 text-sm text-muted-foreground">
              <input
                type="checkbox"
                disabled
                checked={false}
                className="mt-0.5"
              />
              <span>
                Guarda el producto, configura sus unidades y registra un precio
                base positivo. Después podrás habilitar esta modalidad desde
                Editar producto o Configuración por producto.
              </span>
            </label>
          </div>
        ) : null}

        <div className="space-y-2">
          <Label htmlFor={`${mode}-supplier`}>Proveedor</Label>
          <Input
            id={`${mode}-supplier`}
            name="supplier_name"
            defaultValue={product?.supplier_name ?? ""}
            placeholder="Proveedor referencial"
            className="rounded-xl"
          />
        </div>

        <div className="space-y-2 md:col-span-2">
          <Label htmlFor={`${mode}-image`}>Fotografia del producto</Label>
          <Input
            id={`${mode}-image`}
            name="image_file"
            type="file"
            accept="image/jpeg,image/png,image/webp"
            className="rounded-xl"
          />
          <p className="text-xs text-muted-foreground">
            JPEG, PNG o WebP, hasta 5 MB. Al subir una nueva fotografia se
            reemplaza la anterior.
          </p>
          {product?.image_url ? (
            <div
              role="img"
              aria-label={`Fotografia actual de ${product.name}`}
              className="h-24 w-24 rounded-xl border bg-cover bg-center"
              style={{
                backgroundImage: `url(${JSON.stringify(product.image_url)})`,
              }}
            />
          ) : null}
        </div>

        <div className="md:col-span-2 border-b border-border/60 pb-2 pt-3">
          <p className="text-sm font-semibold">Información comercial</p>
          <p className="text-xs text-muted-foreground">Descripción, fotografía y uso en el catálogo.</p>
        </div>

        <div className="space-y-2">
          <Label>Uso comercial</Label>
          <NativeSelect
            name="is_sellable"
            defaultValue={String(product?.is_sellable ?? true)}
          >
            <option value="true">Producto vendible</option>
            <option value="false">Solo compra / uso interno</option>
          </NativeSelect>
        </div>

        <div className="space-y-2 md:col-span-2">
          <Label htmlFor={`${mode}-catalog-description`}>
            Descripcion publica
          </Label>
          <Textarea
            id={`${mode}-catalog-description`}
            name="catalog_description"
            defaultValue={product?.catalog_description ?? ""}
            maxLength={1000}
            placeholder="Descripcion breve para el cliente, sin datos internos."
            className="min-h-24 rounded-xl"
          />
        </div>

        <div className="md:col-span-2 border-b border-border/60 pb-2 pt-3">
          <p className="text-sm font-semibold">Inventario</p>
          <p className="text-xs text-muted-foreground">Define cómo se mide, inventaría y entrega.</p>
        </div>

        <div className="space-y-2">
          <Label>Unidad de inventario</Label>
          {unitLocked ? (
            <input
              type="hidden"
              name="inventory_unit_id"
              value={inventoryUnitId}
            />
          ) : null}
          <NativeSelect
            name={unitLocked ? undefined : "inventory_unit_id"}
            defaultValue={inventoryUnitId}
            disabled={unitLocked}
            onChange={confirmUnitChange}
            originalValue={inventoryUnitId}
          >
            <option value="">Seleccionar</option>
            {availableQbUnits.map((unit) => (
              <option
                key={unit.id}
                value={unit.id}
                disabled={isCurrencyQuantityUnit(unit.symbol)}
              >
                {unit.name} ({unit.symbol})
                {isCurrencyQuantityUnit(unit.symbol)
                  ? " · no usar como cantidad"
                  : ""}
              </option>
            ))}
          </NativeSelect>
        </div>

        <div className="space-y-2">
          <Label htmlFor={`${mode}-stock-min`}>Stock minimo</Label>
          <Input
            id={`${mode}-stock-min`}
            name="stock_min"
            type="number"
            min="0"
            step="0.001"
            defaultValue={product?.stock_min ?? 0}
            required
            className="rounded-xl"
          />
        </div>

        <details className="rounded-xl border p-4 md:col-span-2">
          <summary className="cursor-pointer text-sm font-medium">Opciones avanzadas del producto</summary>
          <div className="mt-3 grid gap-4 sm:grid-cols-2">
            <div className="space-y-2">
              <Label htmlFor={`${mode}-sku`}>SKU</Label>
              <Input
                id={`${mode}-sku`}
                name="sku"
                defaultValue={product?.sku ?? ""}
                placeholder="VER-TOM-001"
                className="rounded-xl"
              />
            </div>

            <div className="space-y-2">
              <Label htmlFor={`${mode}-matrix-color`}>Color en la matriz</Label>
              <Input
                id={`${mode}-matrix-color`}
                name="matrix_color"
                type="color"
                defaultValue={product?.matrix_color ?? "#FFFFFF"}
                className="h-10 cursor-pointer rounded-xl p-1"
              />
            </div>

            <div className="space-y-2 md:col-span-2">
              <Label>Control de peso real</Label>
              <NativeSelect
                name="controls_actual_weight"
                defaultValue={String(product?.controls_actual_weight ?? false)}
              >
                <option value="false">Solo controlar cantidad / unidad</option>
                <option value="true">Controlar también peso real en kg</option>
              </NativeSelect>
              <p className="text-xs text-muted-foreground">
                Se recomienda para frutas, verduras y otros productos variables. El
                recibo usará el peso solo si también existe un precio por kg, libra
                u otra unidad de peso; no lo actives para envases cerrados.
              </p>
            </div>

            <div className="space-y-2 md:col-span-2">
              <Label>Clasificacion de ingreso</Label>
              <NativeSelect
                name="requires_classification"
                defaultValue={String(product?.requires_classification ?? false)}
              >
                <option value="false">No requiere clasificacion</option>
                <option value="true">
                  Requiere clasificacion antes de ingresar a inventario
                </option>
              </NativeSelect>
              <p className="text-xs text-muted-foreground">
                Los productos que requieren clasificacion son solo de compra y no
                pueden publicarse.
              </p>
            </div>

            <div className="space-y-2 md:col-span-2">
              <Label>Unidad base</Label>
              {unitLocked ? (
                <input type="hidden" name="base_unit_id" value={baseUnitId} />
              ) : null}
              <NativeSelect
                name={unitLocked ? undefined : "base_unit_id"}
                defaultValue={baseUnitId}
                disabled={unitLocked}
                onChange={confirmUnitChange}
                originalValue={baseUnitId}
              >
                <option value="">Seleccionar</option>
                {availableQbUnits.map((unit) => (
                  <option
                    key={unit.id}
                    value={unit.id}
                    disabled={isCurrencyQuantityUnit(unit.symbol)}
                  >
                    {unit.name} ({unit.symbol})
                    {isCurrencyQuantityUnit(unit.symbol)
                      ? " · no usar como cantidad"
                      : ""}
                  </option>
                ))}
              </NativeSelect>
              {unitLocked ? (
                <p className="text-xs font-medium text-amber-700">
                  Este producto tiene saldo o movimientos de inventario. Los cambios de unidad requieren una corrección autorizada.
                </p>
              ) : (
                <p className="text-xs text-muted-foreground">
                  La unidad es obligatoria. Las unidades de inventario, precio y
                  pedido se administran en la configuración operativa.
                </p>
              )}
            </div>

            <div className="space-y-2 md:col-span-2">
              <Label>¿En qué unidad se entrega y cobra?</Label>
              <NativeSelect name="price_unit_id" defaultValue={priceUnitId}>
                <option value="">Seleccionar unidad física</option>
                {availableQbUnits.map((unit) => (
                  <option
                    key={unit.id}
                    value={unit.id}
                    disabled={isCurrencyQuantityUnit(unit.symbol)}
                  >
                    {unit.name} ({unit.symbol})
                    {isCurrencyQuantityUnit(unit.symbol)
                      ? " · no usar como cantidad"
                      : ""}
                  </option>
                ))}
              </NativeSelect>
              <p className="text-xs text-muted-foreground">
                Ejemplo: si se entrega y cobra por libra, selecciona LIBRA. El monto
                exacto se registra en el bloque de precio base.
              </p>
            </div>

            <div className="space-y-2">
              <Label htmlFor={`${mode}-catalog-sort-order`}>Orden publico</Label>
              <Input
                id={`${mode}-catalog-sort-order`}
                name="catalog_sort_order"
                type="number"
                min="0"
                step="1"
                defaultValue={product?.catalog_sort_order ?? 0}
                required
                className="rounded-xl"
              />
            </div>

            <div className="space-y-2">
              <Label htmlFor={`${mode}-catalog-min-quantity`}>
                Cantidad minima
              </Label>
              <Input
                id={`${mode}-catalog-min-quantity`}
                name="catalog_min_quantity"
                type="number"
                min="0.001"
                step="0.001"
                defaultValue={product?.catalog_min_quantity ?? 1}
                required
                className="rounded-xl"
              />
            </div>

            <div className="space-y-2">
              <Label htmlFor={`${mode}-catalog-quantity-step`}>
                Incremento permitido
              </Label>
              <Input
                id={`${mode}-catalog-quantity-step`}
                name="catalog_quantity_step"
                type="number"
                min="0.001"
                step="0.001"
                defaultValue={product?.catalog_quantity_step ?? 1}
                required
                className="rounded-xl"
              />
            </div>

          </div>
        </details>
      </div>

      <DialogFooter>
        <Button type="submit" disabled={pending} className="rounded-xl">
          <Save className="size-4" />
          {pending ? "Guardando..." : "Guardar"}
        </Button>
      </DialogFooter>
    </form>
  );
}

function CatalogForm({
  type,
  item,
}: {
  type: "category" | "unit";
  item?: ProductCategory | UnitOfMeasure;
}) {
  const isCategory = type === "category";
  const createAction = isCategory ? createCategoryAction : createUnitAction;
  const updateAction = isCategory ? updateCategoryAction : updateUnitAction;
  const [state, formAction, pending] = useActionState(
    item ? updateAction : createAction,
    initialState,
  );
  useActionToast(state);

  return (
    <form action={formAction} className="space-y-4">
      {item ? <input type="hidden" name="id" value={item.id} /> : null}
      <FormMessage state={state} />
      <div className="space-y-2">
        <Label>Nombre</Label>
        <Input
          name="name"
          defaultValue={item?.name}
          required
          className="rounded-xl"
        />
      </div>
      {isCategory ? (
        <>
          <div className="space-y-2">
            <Label>Descripcion</Label>
            <Textarea
              name="description"
              defaultValue={
                (item as ProductCategory | undefined)?.description ?? ""
              }
              className="rounded-xl"
            />
          </div>
          <div className="space-y-2">
            <Label>Slug publico</Label>
            <Input
              name="catalog_slug"
              defaultValue={
                (item as ProductCategory | undefined)?.catalog_slug ?? ""
              }
              placeholder="verduras-frescas"
              pattern="[a-z0-9]+(?:-[a-z0-9]+)*"
              className="rounded-xl"
            />
            <p className="text-xs text-muted-foreground">
              Si queda vacio, se genera automaticamente desde el nombre.
            </p>
          </div>
          <div className="space-y-2">
            <Label>Orden publico</Label>
            <Input
              name="catalog_sort_order"
              type="number"
              min="0"
              step="1"
              defaultValue={
                (item as ProductCategory | undefined)?.catalog_sort_order ?? 0
              }
              required
              className="rounded-xl"
            />
          </div>
        </>
      ) : (
        <div className="space-y-2">
          <Label>Abreviatura</Label>
          <Input
            name="abbreviation"
            defaultValue={
              (item as UnitOfMeasure | undefined)?.abbreviation ?? ""
            }
            required
            className="rounded-xl"
          />
        </div>
      )}
      <div className="space-y-2">
        <Label>Estado</Label>
        <NativeSelect
          name="is_active"
          defaultValue={String(item?.is_active ?? true)}
        >
          <option value="true">Activo</option>
          <option value="false">Inactivo</option>
        </NativeSelect>
      </div>
      <DialogFooter>
        <Button type="submit" disabled={pending} className="rounded-xl">
          <Save className="size-4" />
          {pending ? "Guardando..." : "Guardar"}
        </Button>
      </DialogFooter>
    </form>
  );
}

function CategoryDeleteDialog({ category }: { category: ProductCategory }) {
  const [state, formAction, pending] = useActionState(
    deleteCategoryAction,
    initialState,
  );
  useActionToast(state);
  const [open, setOpen] = useState(false);

  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild>
        <Button
          variant="ghost"
          size="icon-sm"
          className="text-muted-foreground hover:text-destructive"
        >
          <Trash2 className="size-4" />
          <span className="sr-only">Eliminar categoria</span>
        </Button>
      </DialogTrigger>
      <DialogContent className="sm:max-w-md">
        <DialogHeader>
          <DialogTitle>Eliminar categoria</DialogTitle>
          <DialogDescription>
            ¿Estás seguro de que deseas eliminar la categoria &ldquo;{category.name}&rdquo;?
            Los productos asociados <strong>no se eliminaran</strong>; quedaran asignados como <strong>Sin categoria</strong>.
          </DialogDescription>
        </DialogHeader>
        <form
          action={async (formData) => {
            await formAction(formData);
            setOpen(false);
          }}
          className="space-y-4"
        >
          <input type="hidden" name="id" value={category.id} />
          <FormMessage state={state} />
          <DialogFooter className="gap-2">
            <Button
              type="button"
              variant="outline"
              onClick={() => setOpen(false)}
              disabled={pending}
            >
              Cancelar
            </Button>
            <Button
              type="submit"
              variant="destructive"
              disabled={pending}
            >
              {pending ? "Eliminando..." : "Eliminar categoria"}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}

function CatalogList({
  title,
  icon,
  items,
  type,
  canManage,
}: {
  title: string;
  icon: ReactNode;
  items: Array<ProductCategory | UnitOfMeasure>;
  type: "category" | "unit";
  canManage: boolean;
}) {
  return (
    <Card className="border-white/60 bg-card/92 shadow-sm">
      <CardHeader className="flex flex-row items-center justify-between gap-3 pb-3">
        <CardTitle className="flex items-center gap-2 font-heading text-lg">
          {icon}
          {title}
        </CardTitle>
        {canManage ? (
          <Dialog>
            <DialogTrigger asChild>
              <Button variant="outline" size="sm" className="rounded-xl">
                <Plus className="size-4" />
                Nuevo
              </Button>
            </DialogTrigger>
            <DialogContent className="sm:max-w-lg">
              <DialogHeader>
                <DialogTitle>
                  {type === "category" ? "Nueva categoria" : "Nueva unidad"}
                </DialogTitle>
                <DialogDescription>
                  Completa los datos para agregar el registro.
                </DialogDescription>
              </DialogHeader>
              <CatalogForm type={type} />
            </DialogContent>
          </Dialog>
        ) : null}
      </CardHeader>
      <CardContent className="space-y-3">
        {items.map((item) => (
          <div
            key={item.id}
            className="flex items-center justify-between gap-3 rounded-xl border border-border/70 bg-background/70 px-3 py-2"
          >
            <div className="min-w-0">
              <p className="truncate font-medium">{item.name}</p>
              <p className="text-xs text-muted-foreground">
                {"abbreviation" in item
                  ? item.abbreviation
                  : item.description || "Sin descripcion"}
              </p>
            </div>
            <div className="flex shrink-0 items-center gap-2">
              <StatusBadge active={item.is_active} />
              {canManage ? (
                <>
                  <Dialog>
                    <DialogTrigger asChild>
                      <Button variant="ghost" size="icon-sm">
                        <Edit3 className="size-4" />
                        <span className="sr-only">Editar</span>
                      </Button>
                    </DialogTrigger>
                    <DialogContent className="sm:max-w-lg">
                      <DialogHeader>
                        <DialogTitle>
                          Editar {type === "category" ? "categoria" : "unidad"}
                        </DialogTitle>
                        <DialogDescription>
                          Actualiza el registro seleccionado.
                        </DialogDescription>
                      </DialogHeader>
                      <CatalogForm type={type} item={item} />
                    </DialogContent>
                  </Dialog>
                  {type === "category" ? (
                    <CategoryDeleteDialog category={item as ProductCategory} />
                  ) : null}
                </>
              ) : null}
            </div>
          </div>
        ))}
      </CardContent>
    </Card>
  );
}

function ProductDeactivateForm({ productId }: { productId: string }) {
  const [state, formAction, pending] = useActionState(
    deactivateProductAction,
    initialState,
  );
  useActionToast(state);

  return (
    <form action={formAction}>
      <input type="hidden" name="id" value={productId} />
      <Button variant="outline" size="icon-sm" type="submit" disabled={pending}>
        <Archive className="size-4" />
        <span className="sr-only">Desactivar producto</span>
      </Button>
    </form>
  );
}

function ProductPermanentDeleteForm({ productId, productName }: { productId: string; productName: string }) {
  const [state, formAction, pending] = useActionState(deleteProductPermanentlyAction, initialState);
  const [cleanupState, cleanupAction, cleanupPending] = useActionState(retryDeletedProductImageCleanupAction, initialState);
  const [open, setOpen] = useState(false);
  const [confirmation, setConfirmation] = useState("");
  useActionToast(state);
  useActionToast(cleanupState);

  return <>
    <Dialog open={open} onOpenChange={(next) => { setOpen(next); if (!next) setConfirmation(""); }}>
      <DialogTrigger asChild>
        <Button variant="outline" size="sm" className="text-destructive hover:bg-rose-50">
          <Trash2 className="size-4" />Eliminar definitivamente
        </Button>
      </DialogTrigger>
      <DialogContent className="sm:max-w-lg">
        <DialogHeader>
          <DialogTitle>Eliminar definitivamente</DialogTitle>
          <DialogDescription>
            Se eliminará <strong>{productName}</strong> solo si no tiene stock ni relaciones con operaciones o historial. Esta acción no se puede revertir desde la interfaz. Si hay dependencias, el producto se conserva y se te explicará el motivo; puedes desactivarlo en su lugar.
          </DialogDescription>
        </DialogHeader>
        <form action={formAction} className="space-y-4">
          <input type="hidden" name="id" value={productId} />
          <label className="block space-y-1 text-sm font-medium">Escribe ELIMINAR para confirmar
            <Input name="confirmation" value={confirmation} onChange={(event) => setConfirmation(event.target.value)} autoComplete="off" required />
          </label>
          <FormMessage state={state} />
          <DialogFooter>
            <Button type="button" variant="outline" onClick={() => setOpen(false)} disabled={pending}>Cancelar</Button>
            <Button type="submit" variant="destructive" disabled={pending || confirmation !== "ELIMINAR"}>
              {pending ? "Verificando y eliminando…" : "Eliminar definitivamente"}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
    {state.auditId ? <form action={cleanupAction} className="mt-2 flex items-center gap-2 text-xs">
      <input type="hidden" name="audit_id" value={state.auditId} />
      <span className="text-amber-800">Producto eliminado; la foto quedó pendiente.</span>
      <Button type="submit" size="sm" variant="outline" disabled={cleanupPending}>{cleanupPending ? "Limpiando…" : "Reintentar limpieza de foto"}</Button>
    </form> : null}
  </>;
}

function ProductImageCleanupRow({ item }: { item: PendingProductImageCleanup }) {
  const [state, action, pending] = useActionState(retryDeletedProductImageCleanupAction, initialState);
  useActionToast(state);
  return <form action={action} className="flex flex-wrap items-center justify-between gap-2 border-t p-3 text-sm">
    <input type="hidden" name="audit_id" value={item.id} />
    <div><span className="font-medium">{item.product_name}</span><span className="ml-2 text-xs text-muted-foreground">{item.image_cleanup_status === "failed" ? (item.image_cleanup_error ?? "Limpieza pendiente") : "Limpieza pendiente"}</span></div>
    <Button type="submit" size="sm" variant="outline" disabled={pending}>{pending ? "Reintentando…" : "Reintentar limpieza"}</Button>
  </form>;
}

export function ProductManagement({
  products,
  categories,
  units,
  productIdsWithMovements,
  filters,
  qbUnits,
  qbProductUnitSettings,
  qbProductPresentations,
  qbProductAllowedUnits,
  qbUnitDimensions,
  presentationTariffs,
  qbParametrizationWarning,
  canManage,
  canManagePrice,
  pendingImageCleanups,
  strictStockControl,
  pagination,
  summary,
}: ProductManagementProps) {
  const activeProducts = summary.activeProducts;
  const lowStock = summary.lowStockProducts;
  const qbVisibleProductIds = new Set(
    qbProductUnitSettings
      .filter(
        (settings) =>
          settings.is_qb_active && settings.is_visible_in_qb_catalog,
      )
      .map((settings) => settings.product_id),
  );
  const publicProducts = summary.publicProducts;
  const qbConfiguredProductIds = new Set(
    qbProductUnitSettings.map((settings) => settings.product_id),
  );
  const productsWithMovements = new Set(productIdsWithMovements);
  const qbUnitsById = new Map(qbUnits.map((unit) => [unit.id, unit]));
  const qbSettingsByProduct = new Map(
    qbProductUnitSettings.map((settings) => [settings.product_id, settings]),
  );
  const effectiveUnit = (product: ProductWithRelations) => {
    const settings = qbSettingsByProduct.get(product.id);
    const unitId =
      settings?.base_inventory_unit_id ??
      settings?.inventory_unit_id ??
      settings?.base_unit_id;
    return (
      (unitId ? qbUnitsById.get(unitId)?.symbol : null) ??
      product.unit?.abbreviation ??
      "Sin configurar"
    );
  };

  return (
    <div className="space-y-6">
      {canManage && pendingImageCleanups.length ? <section className="overflow-hidden rounded-xl border border-amber-300 bg-amber-50">
        <div className="p-3"><h2 className="font-semibold text-amber-950">Fotografías pendientes de limpieza</h2><p className="text-xs text-amber-900">El producto ya se eliminó; estos archivos se conservan hasta que sea seguro completar la limpieza.</p></div>
        {pendingImageCleanups.map((item) => <ProductImageCleanupRow key={item.id} item={item} />)}
      </section> : null}
      <div className="grid gap-4 md:grid-cols-2 xl:grid-cols-4">
        <div className="rounded-2xl border border-white/60 bg-white/70 p-4 shadow-sm">
          <p className="text-sm text-muted-foreground">Productos activos</p>
          <p className="mt-2 font-heading text-3xl font-semibold">
            {activeProducts}
          </p>
        </div>
        <div className="rounded-2xl border border-white/60 bg-white/70 p-4 shadow-sm">
          <p className="text-sm text-muted-foreground">Alertas de inventario</p>
          <p className="mt-2 font-heading text-3xl font-semibold">{lowStock}</p>
        </div>
        <div className="rounded-2xl border border-white/60 bg-white/70 p-4 shadow-sm">
          <p className="text-sm text-muted-foreground">Visibles en catalogo</p>
          <p className="mt-2 font-heading text-3xl font-semibold">
            {publicProducts}
          </p>
        </div>
        <div className="rounded-2xl border border-white/60 bg-white/70 p-4 shadow-sm">
          <p className="text-sm text-muted-foreground">Categorias y unidades</p>
          <p className="mt-2 font-heading text-3xl font-semibold">
            {categories.length + units.length}
          </p>
        </div>
      </div>

      <Card className="border-white/60 bg-card/92 shadow-sm">
        <CardHeader className="gap-4">
          <div className="flex flex-col gap-3 lg:flex-row lg:items-center lg:justify-between">
            <div>
              <CardTitle className="font-heading text-xl">
                Catálogo de productos
              </CardTitle>
              <p className="mt-1 text-sm text-muted-foreground">
                Consulta y administra productos, categorías, estados y precios
                base.
              </p>
            </div>
            {!canManage ? (
              <div className="flex flex-wrap gap-2">
                <Badge
                  variant="outline"
                  className="rounded-full border-slate-200 bg-slate-50 text-slate-600"
                >
                  Solo lectura
                </Badge>
              </div>
            ) : null}
          </div>

          <ProductFiltersBar categories={categories} filters={filters} />
        </CardHeader>
        <CardContent>
          <div className="overflow-hidden rounded-2xl border border-border/70">
            <Table>
              <TableHeader>
                <TableRow className="bg-muted/50">
                  <TableHead>Producto</TableHead>
                  <TableHead>Categoria / unidad</TableHead>
                  <TableHead className="text-right">Stock actual</TableHead>
                  <TableHead className="text-right">Stock mínimo</TableHead>
                  <TableHead>Estado</TableHead>
                  <TableHead className="text-right">Acciones</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {products.map((product) => (
                  <TableRow key={product.id}>
                    <TableCell>
                      <div className="flex items-center gap-3">
                        <div className="relative size-11 shrink-0 overflow-hidden rounded-xl border bg-slate-100">
                          {product.image_url ? (
                            <Image
                              src={product.image_url}
                              alt={`Fotografía de ${product.name}`}
                              fill
                              sizes="44px"
                              className="object-cover"
                            />
                          ) : null}
                        </div>
                        <div>
                          <p className="font-medium">{product.name}</p>
                          <p className="text-xs text-muted-foreground">
                            {product.sku || "Sin SKU"}
                          </p>
                        </div>
                      </div>
                    </TableCell>
                    <TableCell>
                      <p>{product.category?.name ?? "Sin categoria"}</p>
                      <p className="text-xs text-muted-foreground">{effectiveUnit(product)}</p>
                    </TableCell>
                    <TableCell className="text-right">
                      <span className={cn("font-semibold", Number(product.stock_current) < 0 ? "text-rose-700" : Number(product.stock_current) === 0 ? "text-rose-600" : Number(product.stock_current) <= Number(product.stock_min) ? "text-amber-700" : "text-emerald-700")}>{formatNumber(product.stock_current)}</span> <span className="text-xs text-muted-foreground">{effectiveUnit(product)}</span>
                    </TableCell>
                    <TableCell className="text-right">
                      {formatNumber(product.stock_min)}
                    </TableCell>
                    <TableCell>
                      <div className="flex flex-wrap gap-1.5">
                        <StatusBadge active={product.is_active} />
                        <StockBadge
                          product={product}
                          strictStockControl={strictStockControl}
                        />
                        {qbVisibleProductIds.has(product.id) ? (
                          <Badge
                            variant="outline"
                            className="rounded-full border-teal-200 bg-teal-50 text-teal-700"
                          >
                            <Eye className="size-3" />
                            Catálogo
                          </Badge>
                        ) : null}
                        {product.is_sellable === false ? (
                          <Badge
                            variant="outline"
                            className="rounded-full border-slate-200 bg-slate-100 text-slate-600"
                          >
                            Solo compra
                          </Badge>
                        ) : null}
                        {qbParametrizationWarning ? null : qbConfiguredProductIds.has(
                            product.id,
                          ) ? (
                          <Badge
                            variant="outline"
                            className="rounded-full border-emerald-200 bg-emerald-50 text-emerald-700"
                          >
                            Configurado
                          </Badge>
                        ) : (
                          <Badge
                            variant="outline"
                            className="rounded-full border-amber-200 bg-amber-50 text-amber-700"
                          >
                            Configuración pendiente
                          </Badge>
                        )}
                      </div>
                    </TableCell>
                    <TableCell>
                      <div className="flex justify-end gap-2">
                        {canManage ? (
                          <>
                            <Dialog
                              defaultOpen={
                                filters.q?.trim().toLocaleLowerCase("es") ===
                                product.name.toLocaleLowerCase("es")
                              }
                            >
                              <DialogTrigger asChild>
                                <Button variant="outline" size="icon-sm">
                                  <Edit3 className="size-4" />
                                  <span className="sr-only">
                                    Editar producto
                                  </span>
                                </Button>
                              </DialogTrigger>
                              <DialogContent className="max-h-[92vh] overflow-y-auto sm:max-w-4xl">
                                <DialogHeader>
                                  <DialogTitle>Editar producto</DialogTitle>
                                  <DialogDescription>
                                    Actualiza los datos base del producto.
                                  </DialogDescription>
                                </DialogHeader>
                                <ProductForm
                                  mode="edit"
                                  product={product}
                                  categories={categories}
                                  qbUnits={qbUnits}
                                  qbSettings={qbSettingsByProduct.get(
                                    product.id,
                                  )}
                                  unitLocked={Number(product.stock_current) !== 0 || productsWithMovements.has(product.id)}
                                />
                                <ProductPresentationsEditor
                                  productId={product.id}
                                  unit={qbUnits.find((unit) => {
                                    const settings = qbSettingsByProduct.get(product.id);
                                    return unit.id === (settings?.base_inventory_unit_id ?? settings?.inventory_unit_id ?? settings?.base_unit_id);
                                  })}
                                  units={qbUnits}
                                  dimensions={qbUnitDimensions}
                                  controlsActualWeight={Boolean(product.controls_actual_weight)}
                                  allowedUnits={qbProductAllowedUnits.filter((allowed) => allowed.product_id === product.id)}
                                  presentations={qbProductPresentations.filter((presentation) => presentation.product_id === product.id)}
                                />
                                <h3 className="font-semibold">Precios</h3>
                                {canManagePrice && presentationTariffs && qbProductPresentations
                                  .filter((presentation) => presentation.product_id === product.id && presentation.is_active && (presentation.allow_order || presentation.allow_sale))
                                  .map((presentation) => (
                                    <PresentationTariffForm key={presentation.id} presentation={presentation}
                                      amount={presentationTariffs[presentation.id] ?? null} />
                                  ))}
                                <ProductPricingEditor
                                  product={product}
                                  settings={qbSettingsByProduct.get(product.id)}
                                  units={qbUnits}
                                  canManage={canManagePrice}
                                />
                                <details className="space-y-3 rounded-xl border p-4">
                                  <summary className="cursor-pointer text-sm font-medium">Configuración avanzada</summary>
                                {qbSettingsByProduct.has(product.id) && (
                                  <CatalogVisibilityForm settings={qbSettingsByProduct.get(product.id)!} />
                                )}
                                <ProductAmountModeControl
                                  productId={product.id}
                                  enabled={Boolean(
                                    qbSettingsByProduct.get(product.id)
                                      ?.supports_amount_bs,
                                  )}
                                  canManage={canManagePrice}
                                />
                                {product.requires_classification ? (
                                  <LazyProductClassificationConfiguration
                                    sourceProduct={product}
                                    canManage={canManage}
                                  />
                                ) : null}
                                </details>
                              </DialogContent>
                            </Dialog>
                            {product.is_active ? (
                              <ProductDeactivateForm productId={product.id} />
                            ) : null}
                            <ProductPermanentDeleteForm productId={product.id} productName={product.name} />
                          </>
                        ) : (
                          <span className="text-xs text-muted-foreground">
                            Lectura
                          </span>
                        )}
                      </div>
                    </TableCell>
                  </TableRow>
                ))}
              </TableBody>
            </Table>
          </div>

          {!products.length ? (
            <div className="flex flex-col items-center justify-center gap-3 py-12 text-center">
              <Boxes className="size-8 text-muted-foreground" />
              <div>
                <p className="font-medium">
                  No hay productos para estos filtros
                </p>
                <p className="mt-1 text-sm text-muted-foreground">
                  Ajusta la busqueda o registra el primer producto.
                </p>
              </div>
              <Button asChild variant="outline" className="rounded-xl">
                <Link href="/productos">Limpiar filtros</Link>
              </Button>
            </div>
          ) : null}

          {pagination.totalPages > 1 ? (
            <div className="mt-4 flex flex-col gap-3 border-t pt-4 sm:flex-row sm:items-center sm:justify-between">
              <p className="text-sm text-muted-foreground">
                Mostrando {(pagination.page - 1) * pagination.pageSize + 1}–
                {Math.min(
                  pagination.page * pagination.pageSize,
                  pagination.total,
                )}{" "}
                de {pagination.total}
              </p>
              <div className="flex items-center gap-2">
                {pagination.page > 1 ? (
                  <Button asChild variant="outline" size="sm">
                    <Link
                      href={productPageHref(filters, pagination.page - 1)}
                      scroll={false}
                    >
                      Anterior
                    </Link>
                  </Button>
                ) : (
                  <Button variant="outline" size="sm" disabled>
                    Anterior
                  </Button>
                )}
                <span className="px-2 text-sm text-muted-foreground">
                  Página {pagination.page} de {pagination.totalPages}
                </span>
                {pagination.page < pagination.totalPages ? (
                  <Button asChild variant="outline" size="sm">
                    <Link
                      href={productPageHref(filters, pagination.page + 1)}
                      scroll={false}
                    >
                      Siguiente
                    </Link>
                  </Button>
                ) : (
                  <Button variant="outline" size="sm" disabled>
                    Siguiente
                  </Button>
                )}
              </div>
            </div>
          ) : null}
        </CardContent>
      </Card>

      <div className="grid gap-4 xl:grid-cols-2">
        <CatalogList
          title="Categorias"
          icon={<Tags className="size-5" />}
          items={categories}
          type="category"
          canManage={canManage}
        />
        <CatalogList
          title="Unidades de medida"
          icon={<Ruler className="size-5" />}
          items={units}
          type="unit"
          canManage={canManage}
        />
      </div>
    </div>
  );
}
