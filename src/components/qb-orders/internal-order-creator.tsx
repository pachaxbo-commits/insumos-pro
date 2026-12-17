"use client";

import {
  useEffect,
  useMemo,
  useRef,
  useState,
  useTransition,
  type FormEvent,
} from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import {
  CalendarDays,
  Clock3,
  Plus,
  Search,
  Send,
  ShoppingCart,
  X,
} from "lucide-react";

import { Button } from "@/components/ui/button";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import {
  resolveQbCommercialOrderUnitAction,
  createQbInternalOrderAction,
  updateQbInternalOrderAction,
} from "@/lib/qb-orders/actions";
import { getAverageRepeatableOrderAction } from "@/lib/qb-orders/creation-actions";
import { serializeOrderItems } from "@/lib/qb-orders/draft-payload";
import { cn } from "@/lib/utils";
import type { QbCatalogProduct } from "@/types/qb-catalog";
import type {
  QbInternalOrder,
  QbInternalOrderCreationData,
  QbOrderActionState,
  QbRepeatableOrder,
} from "@/types/qb-orders";

const initialState: QbOrderActionState = { success: false };
const PRODUCT_BATCH_SIZE = 40;
const MAX_ORDER_PRODUCTS = 100;

type DraftLine = {
  key: number;
  orderItemId?: string;
  expectedVersion?: number;
  productId: string;
  allowedUnitId: string;
  quantity: string;
  notes: string;
};

function shortDate(value: string) {
  return new Intl.DateTimeFormat("es-BO", {
    timeZone: "America/La_Paz",
    day: "2-digit",
    month: "2-digit",
    year: "numeric",
  }).format(new Date(value));
}

function boliviaToday() {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: "America/La_Paz",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).formatToParts(new Date());
  const value = Object.fromEntries(parts.map((part) => [part.type, part.value]));
  return `${value.year}-${value.month}-${value.day}`;
}

function boliviaTomorrow() {
  const date = new Date(`${boliviaToday()}T12:00:00-04:00`);
  date.setUTCDate(date.getUTCDate() + 1);
  return date.toISOString().slice(0, 10);
}

function initialDraftLines(order?: QbInternalOrder): DraftLine[] {
  return (order?.items ?? []).map((item, index) => ({
    key: index + 1,
    orderItemId: item.id,
    expectedVersion: item.rowVersion,
    productId: item.productId,
    allowedUnitId: item.allowedUnitId,
    quantity: String(item.requestedQuantity),
    notes: item.notes ?? "",
  }));
}

function normalizeSearch(value: string) {
  return value
    .normalize("NFD")
    .replace(/\p{Diacritic}/gu, "")
    .toLocaleLowerCase("es")
    .trim();
}

export function InternalOrderCreator({
  customers,
  products: originalProducts,
  initiallyOpen = false,
  editingOrder,
  onCancelEdit,
}: QbInternalOrderCreationData & {
  initiallyOpen?: boolean;
  editingOrder?: QbInternalOrder | null;
  onCancelEdit?: () => void;
}) {
  const router = useRouter();
  const editing = Boolean(editingOrder);
  const maxSelectedProducts = editing ? 30 : MAX_ORDER_PRODUCTS;
  const startingLines = initialDraftLines(editingOrder ?? undefined);
  const [extraUnits,setExtraUnits] = useState<Record<string, {id:string;label:string}[]>>({});
  const [customUnitLine,setCustomUnitLine] = useState<number | null>(null);
  const [resolvingUnit,setResolvingUnit] = useState(false);
  const [unitError,setUnitError] = useState("");
  const products=useMemo(()=>originalProducts.map(product=>({...product,allowedUnits:[...product.allowedUnits,...(extraUnits[product.id]??[]).filter(unit=>!product.allowedUnits.some(existing=>existing.id===unit.id)).map(unit=>({...unit,kind:"universal_unit" as const,minQuantity:1,quantityStep:1,isDefault:false,sortOrder:999}))]})),[originalProducts,extraUnits]);
  const [open, setOpen] = useState(initiallyOpen || editing);
  const [step, setStep] = useState<1 | 2>(1);
  const [customerId, setCustomerId] = useState(
    editingOrder?.customerAccountId ?? "",
  );
  const [locationId, setLocationId] = useState(
    editingOrder?.customerLocationId ?? "",
  );
  const [operationalDate, setOperationalDate] = useState(
    editingOrder?.operationalDate ?? boliviaTomorrow,
  );
  const [customerNotes, setCustomerNotes] = useState(
    editingOrder?.customerNotes ?? "",
  );
  const [editReason, setEditReason] = useState("");
  const [idempotencyKey, setIdempotencyKey] = useState(() =>
    initiallyOpen || editing ? crypto.randomUUID() : "",
  );
  const [nextLineKey, setNextLineKey] = useState(startingLines.length + 1);
  const [lines, setLines] = useState<DraftLine[]>(startingLines);
  const [productSearch, setProductSearch] = useState("");
  const [selectedCategory, setSelectedCategory] = useState<string>("all");
  const [catalogLimit, setCatalogLimit] = useState(PRODUCT_BATCH_SIZE);
  const [selectionMessage, setSelectionMessage] = useState("");
  const [cartOpen, setCartOpen] = useState(false);
  const [stepMessage, setStepMessage] = useState("");
  const [state, setState] = useState<QbOrderActionState>(initialState);
  const [pending, startTransition] = useTransition();
  const [historyPending, startHistoryTransition] = useTransition();
  const [history, setHistory] = useState<QbRepeatableOrder | null>(null);
  const [historyChecked, setHistoryChecked] = useState(false);
  const [historyError, setHistoryError] = useState("");
  const formRef = useRef<HTMLFormElement>(null);
  const submissionInFlightRef = useRef(false);
  const historyRequestRef = useRef(0);
  const catalogSentinelRef = useRef<HTMLDivElement>(null);
  const catalogScrollContainerRef = useRef<HTMLDivElement>(null);
  const selectedProductToFocusRef = useRef<string | null>(null);
  const focusProductAfterCartCloseRef = useRef(false);
  const selectedCustomer = customers.find(
    (customer) => customer.id === customerId,
  );
  const linesByProductId = useMemo(
    () => new Map(lines.map((line) => [line.productId, line])),
    [lines],
  );
  const productIndex = useMemo(
    () => new Map(products.map((product) => [product.id, product])),
    [products],
  );
  const selectedLinesAlphabetical = useMemo(
    () =>
      [...lines].sort((left, right) =>
        (productIndex.get(left.productId)?.name ?? "").localeCompare(
          productIndex.get(right.productId)?.name ?? "",
          "es",
        ),
      ),
    [lines, productIndex],
  );

  const categoryFilters = useMemo(() => {
    const counts = new Map<string, number>();
    const names = new Map<string, string>();
    let noneCount = 0;
    for (const p of products) {
      if (p.categoryId && p.categoryName) {
        counts.set(p.categoryId, (counts.get(p.categoryId) || 0) + 1);
        names.set(p.categoryId, p.categoryName);
      } else {
        noneCount += 1;
      }
    }
    const list = Array.from(counts.entries())
      .map(([id, count]) => ({ id, name: names.get(id)!, count }))
      .sort((a, b) => a.name.localeCompare(b.name, "es"));
    return { list, noneCount };
  }, [products]);

  const catalogGroups = useMemo(() => {
    const query = normalizeSearch(productSearch);
    const matchesSearch = (product: QbCatalogProduct) => {
      if (!query) return true;
      return normalizeSearch(
        `${product.name} ${product.categoryName ?? ""}`,
      ).includes(query);
    };
    const matchesCategory = (product: QbCatalogProduct) => {
      if (selectedCategory === "all") return true;
      if (selectedCategory === "none") return !product.categoryId;
      return product.categoryId === selectedCategory;
    };
    const lastOrderIds = [
      ...new Set(history?.lines.map((line) => line.productId) ?? []),
    ].filter((productId) => productIndex.has(productId));
    const lastOrderSet = new Set(lastOrderIds);
    const latest = lastOrderIds
      .map((productId) => productIndex.get(productId)!)
      .filter(
        (product) =>
          product && matchesSearch(product) && matchesCategory(product),
      );
    const alphabetical = products
      .filter(
        (product) =>
          !lastOrderSet.has(product.id) &&
          matchesSearch(product) &&
          matchesCategory(product),
      )
      .sort((left, right) => left.name.localeCompare(right.name, "es"));

    return {
      latest,
      alphabetical,
      visibleAlphabetical: alphabetical.slice(0, catalogLimit),
    };
  }, [
    catalogLimit,
    history,
    productIndex,
    productSearch,
    products,
    selectedCategory,
  ]);

  const handleProductSearchChange = (val: string) => {
    setProductSearch(val);
    setCatalogLimit(PRODUCT_BATCH_SIZE);
  };

  const handleSelectCategory = (catId: string) => {
    setSelectedCategory(catId);
    setCatalogLimit(PRODUCT_BATCH_SIZE);
  };

  const handleCatalogScroll = (e: React.UIEvent<HTMLDivElement>) => {
    const { scrollTop, scrollHeight, clientHeight } = e.currentTarget;
    if (scrollHeight - scrollTop - clientHeight < 300) {
      setCatalogLimit((current) => {
        if (current >= catalogGroups.alphabetical.length) return current;
        return Math.min(
          current + PRODUCT_BATCH_SIZE,
          catalogGroups.alphabetical.length,
        );
      });
    }
  };

  useEffect(() => {
    const target = catalogSentinelRef.current;
    const root = catalogScrollContainerRef.current;
    if (!target) return;

    const observer = new IntersectionObserver(
      (entries) => {
        if (entries[0].isIntersecting) {
          setCatalogLimit((current) =>
            Math.min(
              current + PRODUCT_BATCH_SIZE,
              catalogGroups.alphabetical.length,
            ),
          );
        }
      },
      { root: root ?? null, rootMargin: "300px" },
    );

    observer.observe(target);
    return () => observer.disconnect();
  }, [catalogGroups.alphabetical.length]);

  useEffect(() => {
    const productId = selectedProductToFocusRef.current;
    if (!productId) return;
    const target = document.querySelector<HTMLElement>(`[data-order-product-id="${productId}"]`);
    if (!target) return;
    selectedProductToFocusRef.current = null;
    target.scrollIntoView({ block: "center", behavior: "smooth" });
    target.focus({ preventScroll: true });
  }, [cartOpen, catalogGroups.latest, catalogGroups.visibleAlphabetical, selectedCategory, productSearch]);

  useEffect(() => {
    const request = ++historyRequestRef.current;
    if (!customerId || !locationId) return;

    startHistoryTransition(async () => {
      setHistoryError("");
      const result = await getAverageRepeatableOrderAction(
        customerId,
        locationId,
      );
      if (request !== historyRequestRef.current) return;
      if (result.success) {
        setHistory(result.order);
        setHistoryChecked(true);
      } else {
        setHistoryError(result.message);
        setHistoryChecked(true);
      }
    });
  }, [customerId, locationId]);

  const itemsPayload = useMemo(
    () => serializeOrderItems(lines),
    [lines],
  );

  function updateLine(key: number, patch: Partial<DraftLine>) {
    setLines((current) =>
      current.map((line) => (line.key === key ? { ...line, ...patch } : line)),
    );
  }

  function toggleProduct(productId: string) {
    const selectedLine = linesByProductId.get(productId);
    if (selectedLine) {
      setLines((current) =>
        current.filter((line) => line.productId !== productId),
      );
      setSelectionMessage("");
      return;
    }
    if (lines.length >= maxSelectedProducts) {
      setSelectionMessage(
        `Puedes incluir hasta ${maxSelectedProducts} productos por pedido.`,
      );
      return;
    }
    const product = products.find((item) => item.id === productId);
    const suggestion = history?.lines.find(
      (item) => item.productId === productId,
    );
    const defaultUnit =
      product?.allowedUnits.find(
        (unit) => unit.id === suggestion?.allowedUnitId,
      ) ??
      product?.allowedUnits.find((unit) => unit.isDefault) ??
      product?.allowedUnits[0];
    if (!product || !defaultUnit) return;
    setLines((current) => [
      ...current,
      {
        key: nextLineKey,
                orderItemId: undefined,
                expectedVersion: undefined,
        productId,
        allowedUnitId: defaultUnit.id,
        quantity: String(
          suggestion?.inputMode === "quantity"
            ? suggestion.quantity
            : Math.max(defaultUnit.minQuantity, 0.5),
        ),
        notes: "",
      },
    ]);
    setNextLineKey((current) => current + 1);
    setSelectionMessage("");
  }

  function resetProductSelection() {
    setLines([]);
    setProductSearch("");
    setCatalogLimit(PRODUCT_BATCH_SIZE);
    setSelectionMessage("");
  }

  function returnToSelectedProduct(productId: string) {
    const product = productIndex.get(productId);
    if (!product) return;
    selectedProductToFocusRef.current = productId;
    focusProductAfterCartCloseRef.current = true;
    setCartOpen(false);
    setSelectedCategory("all");
    setProductSearch(product.name);
    setCatalogLimit(PRODUCT_BATCH_SIZE);
  }

  function selectedProductsList() {
    return selectedLinesAlphabetical.length ? (
      <ul className="space-y-2">
        {selectedLinesAlphabetical.map((line) => {
          const product = productIndex.get(line.productId);
          const unit = product?.allowedUnits.find(
            (item) => item.id === line.allowedUnitId,
          );
          return (
            <li
              key={line.key}
              className="flex min-w-0 items-start justify-between gap-3 rounded-lg border border-slate-200 bg-white p-3 text-sm"
            >
              <div className="min-w-0 flex-1">
                <p className="break-words font-semibold text-slate-900">
                  {product?.name ?? "Producto"}
                </p>
                <p className="mt-0.5 text-xs tabular-nums text-slate-700">
                  {line.quantity || "—"} {unit?.label ?? "Unidad"}
                </p>
                {line.notes.trim() ? (
                  <p className="mt-1 whitespace-pre-wrap break-words text-xs text-slate-500">
                    {line.notes}
                  </p>
                ) : null}
              </div>
              <div className="flex shrink-0 gap-1">
                <Button
                  type="button"
                  size="xs"
                  variant="outline"
                  onClick={() => returnToSelectedProduct(line.productId)}
                >
                  Editar
                </Button>
                <Button
                  type="button"
                  size="xs"
                  variant="ghost"
                  className="text-rose-700"
                  onClick={() => toggleProduct(line.productId)}
                  aria-label={`Quitar ${product?.name ?? "producto"}`}
                >
                  Quitar
                </Button>
              </div>
            </li>
          );
        })}
      </ul>
    ) : (
      <p className="rounded-lg border border-dashed bg-white px-3 py-8 text-center text-sm text-slate-500">
        Todavía no seleccionaste productos.
      </p>
    );
  }

  async function chooseCommercialUnit(productId:string,lineKey:number,label:string) {
    setUnitError("");setResolvingUnit(true);
    updateLine(lineKey,{allowedUnitId:""});
    try {
      const result=await resolveQbCommercialOrderUnitAction(productId,label);
      if(result.error || !result.id) {setUnitError(result.error ?? "No se pudo elegir la unidad.");return;}
      setExtraUnits(current=>({...current,[productId]:[...(current[productId]??[]).filter(unit=>unit.id!==result.id),{id:result.id!,label:result.label!}]}));
      updateLine(lineKey,{allowedUnitId:result.id});setCustomUnitLine(null);
    } catch {setUnitError("No se pudo comprobar la unidad. Conservamos las cantidades del pedido.");}
    finally {setResolvingUnit(false);}
  }

  function productRow(productId: string) {
    const product = productIndex.get(productId);
    if (!product) return null;
    const line = linesByProductId.get(productId);
    const selected = Boolean(line);
    const allowedUnit = line
      ? product.allowedUnits.find((unit) => unit.id === line.allowedUnitId)
      : undefined;
    const suggestedUnitId = history?.lines.find(
      (item) => item.productId === productId,
    )?.allowedUnitId;
    const visibleUnit =
      product.allowedUnits.find((unit) => unit.id === suggestedUnitId) ??
      product.allowedUnits.find((unit) => unit.isDefault) ??
      product.allowedUnits[0];

    return (
      <div
        data-order-product-id={product.id}
        key={product.id}
        role="button"
        tabIndex={0}
        aria-pressed={selected}
        aria-label={`${selected ? "Quitar" : "Seleccionar"} ${product.name}`}
        onClick={(event) => {
          if (!(event.target as HTMLElement).closest("label, input, select, textarea, button")) {
            toggleProduct(product.id);
          }
        }}
        onKeyDown={(event) => {
          if (event.target === event.currentTarget && (event.key === "Enter" || event.key === " ")) {
            event.preventDefault();
            toggleProduct(product.id);
          }
        }}
        className={cn(
          "cursor-pointer rounded-xl transition-all duration-150 touch-manipulation",
          selected
            ? "border-2 border-emerald-500 bg-emerald-50/80 p-3 shadow-sm ring-1 ring-emerald-500/20"
            : "border border-slate-200/90 bg-white p-2.5 hover:border-emerald-300 hover:bg-slate-50/50 shadow-xs",
        )}
      >
        <div className="flex items-start gap-2.5">
          <input
            type="checkbox"
            aria-label={`Seleccionar ${product.name}`}
            checked={selected}
            onChange={() => toggleProduct(product.id)}
            className="mt-0.5 size-4.5 shrink-0 rounded border-slate-300 accent-emerald-700 focus:ring-emerald-500"
          />
          <div className="min-w-0 flex-1">
            <span
              className={cn(
                "text-sm leading-snug break-words",
                selected
                  ? "font-semibold text-emerald-950"
                  : "font-medium text-slate-800",
              )}
            >
              {product.name}
            </span>
          </div>
          {!line && visibleUnit?.label ? (
            <span className="shrink-0 text-[11px] font-medium text-slate-400">
              {visibleUnit.label}
            </span>
          ) : null}
        </div>
        {line ? (
          <div className="mt-2.5 grid gap-2 border-t border-emerald-200/70 pt-2 sm:grid-cols-[minmax(110px,1fr)_minmax(100px,1fr)]">
            <label className="space-y-1 text-xs font-medium text-slate-700">
              Unidad <span className="text-blue-700">*</span>
              <select
                aria-label={`Unidad de ${product.name}`}
                value={line.allowedUnitId}
                disabled={resolvingUnit}
                onChange={(event) => {
                  if(event.target.value === "custom") {setCustomUnitLine(line.key);updateLine(line.key,{allowedUnitId:""});}
                  else if(event.target.value.startsWith("commercial:")) void chooseCommercialUnit(product.id,line.key,event.target.value.slice(11));
                  else {setCustomUnitLine(null);updateLine(line.key,{allowedUnitId:event.target.value});}
                }}
                required
                className="h-9 w-full rounded-md border border-slate-300 bg-white px-2 text-sm shadow-xs focus:border-emerald-600 focus:ring-1 focus:ring-emerald-600"
              >
                <option value="" disabled>Seleccionar unidad</option>
                {[...new Set([...(product.commercialLabels ?? []),"SACO","CAJA","PAQUETE","BOLSA","CARGA"])].filter(label=>!product.allowedUnits.some(unit=>unit.label.trim().toLocaleUpperCase("es")===label)).map(label=><option key={label} value={`commercial:${label}`}>{label}</option>)}
                {product.allowedUnits.map((unit) => (
                  <option key={unit.id} value={unit.id}>
                    {unit.label}{product.allowedUnits.some((other) => other.label === unit.label && other.kind !== unit.kind)
                                    ? unit.kind === "product_presentation" ? " · cantidad fija" : " · unidad comercial"
                                    : ""}
                  </option>
                ))}
                <option value="custom">Escribir otra unidad…</option>
              </select>
              {resolvingUnit && !line.allowedUnitId ? <span className="block text-xs text-slate-500">Seleccionando unidad…</span> : null}
              {customUnitLine===line.key ? <Input autoFocus maxLength={120} aria-label={`Otra unidad de ${product.name}`} placeholder="Ej.: MANOJO" onBlur={event=>{if(event.target.value.trim())void chooseCommercialUnit(product.id,line.key,event.target.value);}} onKeyDown={event=>{if(event.key==="Enter"){event.preventDefault();event.currentTarget.blur();}}} /> : null}
              {!line.allowedUnitId && unitError ? <p role="alert" className="text-xs text-amber-800">{unitError}</p> : null}
            </label>
            <label className="space-y-1 text-xs font-medium text-slate-700">
              Cantidad <span className="text-blue-700">*</span>
              <Input
                aria-label={`Cantidad de ${product.name}`}
                type="number"
                min={Math.max(allowedUnit?.minQuantity ?? 0.5, 0.5)}
                step="0.5"
                value={line.quantity}
                onChange={(event) =>
                  updateLine(line.key, { quantity: event.target.value })
                }
                required
                className="h-9 border-slate-300 bg-white shadow-xs focus-visible:border-emerald-600 focus-visible:ring-emerald-600"
              />
            </label>
            <label className="space-y-1 text-xs font-medium text-slate-700 sm:col-span-2">
              Observación
              <Textarea
                aria-label={`Nota de ${product.name}`}
                value={line.notes}
                onChange={(event) =>
                  updateLine(line.key, { notes: event.target.value })
                }
                placeholder="Nota opcional"
                maxLength={500}
                rows={1}
                className="min-h-9 resize-y whitespace-pre-wrap border-slate-300 bg-white shadow-xs focus-visible:border-emerald-600 focus-visible:ring-emerald-600"
                onKeyDown={(event) => event.stopPropagation()}
              />
            </label>
          </div>
        ) : null}
      </div>
    );
  }

  function selectCustomer(value: string) {
    setStepMessage("");
    resetHistorySelection();
    const customer = customers.find((item) => item.id === value);
    setCustomerId(value);
    setLocationId(
      customer?.locations.find((location) => location.isPrimary)?.id ??
        customer?.locations[0]?.id ??
        "",
    );
  }

  function resetHistorySelection() {
    historyRequestRef.current += 1;
    setHistory(null);
    setHistoryChecked(false);
    setHistoryError("");
  }

  function openForm() {
    setIdempotencyKey((current) => current || crypto.randomUUID());
    setOpen(true);
  }

  function resetAfterConfirmedCreation() {
    setStep(1);
    setStepMessage("");
    setCustomerId("");
    setLocationId("");
    setOperationalDate(boliviaTomorrow());
    setCustomerNotes("");
    setHistory(null);
    setHistoryChecked(false);
    resetProductSelection();
    setNextLineKey(1);
    setIdempotencyKey(crypto.randomUUID());
    formRef.current?.reset();
  }

  function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (step !== 2 || resolvingUnit || customUnitLine!==null || lines.some(line=>!line.allowedUnitId)) return;
    if (submissionInFlightRef.current || (!editing && !idempotencyKey)) return;

    const formData = new FormData(event.currentTarget);
    submissionInFlightRef.current = true;
    startTransition(async () => {
      try {
        const result = editing
          ? await updateQbInternalOrderAction(state, formData)
          : await createQbInternalOrderAction(state, formData);
        setState(result);
        if (!editing && result.success && result.orderId && result.reference) {
          resetAfterConfirmedCreation();
        }
        if (editing && result.success) {
          router.refresh();
          onCancelEdit?.();
        }
      } catch {
        setState({
          success: false,
          message:
            "No pudimos confirmar el envío. Conservamos tus datos para que puedas intentarlo nuevamente.",
        });
      } finally {
        submissionInFlightRef.current = false;
      }
    });
  }

  if (!customers.length || !products.length) {
    return (
      <Card className="border-amber-200 bg-amber-50/70">
        <CardHeader>
          <CardTitle>Falta una configuración para crear pedidos</CardTitle>
          <p className="text-sm text-amber-900/80">
            El pedido necesita al menos un cliente con ubicación y un producto con unidad habilitada.
          </p>
        </CardHeader>
        <CardContent className="flex flex-wrap gap-2">
          {!customers.length ? (
            <Button asChild variant="outline">
              <Link href="/clientes">Crear o revisar clientes</Link>
            </Button>
          ) : null}
          {!products.length ? (
            <Button asChild variant="outline">
              <Link href="/productos">Configurar productos y unidades</Link>
            </Button>
          ) : null}
        </CardContent>
      </Card>
    );
  }

  if (!open) {
    return (
      <Button type="button" onClick={openForm}>
        <Plus className="size-4" />
        Nuevo pedido
      </Button>
    );
  }

  return (
    <Card className="gap-0 border-emerald-200">
      <CardHeader className="flex flex-row flex-wrap items-start justify-between gap-x-8 gap-y-3 pb-3">
        <div className="min-w-0 flex-1">
          <CardTitle>{editing ? "Editar pedido" : "Nuevo pedido"}</CardTitle>
          <p className="mt-1 text-sm text-muted-foreground">
            {editing
              ? `Actualiza ${editingOrder?.reference}. Si Preparación ya inició, las líneas afectadas deberán revisarse nuevamente; las líneas entregadas no se pueden modificar.`
              : "Registra el pedido y envíalo al checklist de preparación."}
          </p>
        </div>
        <Button
          type="button"
          variant="outline"
          className="min-h-11 shrink-0 border-2 border-blue-600 bg-white px-5 font-semibold text-blue-800 shadow-sm hover:bg-blue-50"
          onClick={() => {
            if (editing) onCancelEdit?.();
            else setOpen(false);
          }}
          disabled={pending}
        >
          Cerrar
        </Button>
      </CardHeader>
      <CardContent>
        <form ref={formRef} onSubmit={handleSubmit} className="space-y-4">
          <input type="hidden" name="order_mode" value="registered" />
          <input type="hidden" name="idempotency_key" value={idempotencyKey} />
          <input type="hidden" name="items" value={itemsPayload} />
          <input type="hidden" name="edit_reason" value={editReason} />
          {editingOrder ? (
            <>
              <input type="hidden" name="order_id" value={editingOrder.id} />
              <input
                type="hidden"
                name="expected_updated_at"
                value={editingOrder.updatedAt}
              />
              <input
                type="hidden"
                name="customer_account_id"
                value={customerId}
              />
              <input
                type="hidden"
                name="customer_location_id"
                value={locationId}
              />
            </>
          ) : null}

          <div className="border-b pb-2 text-sm font-semibold text-emerald-900" aria-live="polite">
            {step === 1 ? "Datos del pedido" : "Productos del pedido"}
          </div>

          <div className={step === 1 ? "space-y-3" : "hidden"}>
            <p className="text-sm text-muted-foreground"><span className="font-semibold text-blue-700">*</span> Campos obligatorios</p>
            <div className="grid gap-3 lg:grid-cols-2">
              <div className="space-y-2">
                <Label htmlFor="internal-customer" className="text-sm font-semibold">Cliente <span className="text-blue-700">*</span></Label>
                <select
                  id="internal-customer"
                  name={editing ? undefined : "customer_account_id"}
                  value={customerId}
                  onChange={(event) => selectCustomer(event.target.value)}
                  required
                  disabled={editing}
                  className="h-12 w-full rounded-md border bg-background px-3 text-base"
                >
                  <option value="">Seleccionar cliente</option>
                  {customers.map((customer) => (
                    <option key={customer.id} value={customer.id}>
                      {customer.label} — {customer.responsibleName}
                    </option>
                  ))}
                </select>
              </div>
              <div className="space-y-2">
                <Label htmlFor="internal-location" className="text-sm font-semibold">Ubicación <span className="text-blue-700">*</span></Label>
                <select
                  id="internal-location"
                  name={editing ? undefined : "customer_location_id"}
                  value={locationId}
                  onChange={(event) => {
                    setStepMessage("");
                    resetHistorySelection();
                    setLocationId(event.target.value);
                  }}
                  required
                  disabled={editing}
                  className="h-12 w-full rounded-md border bg-background px-3 text-base"
                >
                  <option value="">Seleccionar ubicación</option>
                  {(selectedCustomer?.locations ?? []).map((location) => (
                    <option key={location.id} value={location.id}>
                      {location.label} — {location.address}
                    </option>
                  ))}
                </select>
              </div>
              <div className="space-y-2">
                <Label
                  htmlFor="internal-operational-date"
                  className="flex items-center gap-2 text-sm font-semibold"
                >
                  <CalendarDays className="size-4 text-emerald-700" />
                  Fecha de entrega <span className="text-blue-700">*</span>
                </Label>
                <Input
                  id="internal-operational-date"
                  name={editingOrder?.preparation ? undefined : "operational_date"}
                  type="date"
                  min={boliviaToday()}
                  value={operationalDate}
                  onChange={(event) => {
                    setStepMessage("");
                    setOperationalDate(event.target.value);
                  }}
                  required
                  disabled={Boolean(editingOrder?.preparation)}
                  className="h-12 text-base"
                />
                {editingOrder?.preparation ? (
                  <input type="hidden" name="operational_date" value={operationalDate} />
                ) : null}
                <p className="text-xs text-muted-foreground">
                  {editingOrder?.preparation
                    ? "La fecha queda fija después de iniciar Preparación."
                    : "El pedido aparecerá en la planilla de esta fecha."}
                </p>
              </div>
            </div>

            {editingOrder?.preparation ? (
              <div className="space-y-2 rounded-lg border border-amber-300 bg-amber-50 p-3">
                <Label htmlFor="internal-edit-reason" className="font-semibold text-amber-950">
                  Motivo del cambio <span className="text-rose-700">*</span>
                </Label>
                <Textarea
                  id="internal-edit-reason"
                  value={editReason}
                  onChange={(event) => setEditReason(event.target.value)}
                  minLength={3}
                  maxLength={500}
                  rows={2}
                  required
                  placeholder="Ej.: el cliente agregó dos unidades antes de la entrega"
                />
                <p className="text-xs text-amber-900">
                  Las líneas ya entregadas no se editan. Si cambia una línea medida, se conserva su medición y vuelve a revisión.
                </p>
              </div>
            ) : null}

            {customerId && selectedCustomer && selectedCustomer.locations.length === 0 ? (
              <div className="rounded-lg border border-amber-200 bg-amber-50 p-3 text-sm text-amber-900">
                Este cliente no tiene una ubicación de entrega. <Link href="/clientes" className="font-semibold underline">Agrégala en Clientes</Link> para continuar.
              </div>
            ) : null}

            {customerId && locationId ? (
              <section
                className="rounded-xl border border-emerald-200 bg-emerald-50/50 p-4"
                aria-labelledby="order-average-title"
              >
                <div className="flex flex-wrap items-start justify-between gap-3">
                  <div>
                    <h3
                      id="order-average-title"
                      className="flex items-center gap-2 font-semibold"
                    >
                      <Clock3 className="size-4 text-emerald-700" />
                      Promedio de los últimos 8 pedidos
                    </h3>
                    {historyPending ? (
                      <p className="mt-1 text-sm text-muted-foreground">
                        Calculando el promedio del historial…
                      </p>
                    ) : history ? (
                      <div className="mt-2 space-y-1 text-sm">
                        <p>
                          {history.sampleSize} pedido
                          {history.sampleSize === 1 ? "" : "s"} disponible
                          {history.sampleSize === 1 ? "" : "s"} ·{" "}
                          {history.lines.length} productos
                        </p>
                        <p className="text-muted-foreground">
                          Período: {shortDate(history.oldestSubmittedAt)} al{" "}
                          {shortDate(history.submittedAt)}. Las cantidades
                          consideran como cero los productos que no aparecieron
                          en alguno de esos pedidos.
                        </p>
                        <p className="font-medium text-emerald-800">
                          Historial cargado automáticamente. Marca únicamente
                          los productos que necesites; la cantidad sugerida
                          seguirá siendo editable.
                        </p>
                        {!history.sameLocation ? (
                          <p className="font-medium text-amber-800">
                            El promedio incluye pedidos de otras ubicaciones. La
                            ubicación seleccionada no cambiará.
                          </p>
                        ) : null}
                      </div>
                    ) : historyChecked && !historyError ? (
                      <div className="mt-2 space-y-1 text-sm">
                        <span className="inline-block rounded bg-slate-200 px-2 py-0.5 text-xs font-semibold text-slate-800">
                          Sin historial
                        </span>
                        <p className="text-muted-foreground">
                          Este cliente todavía no tiene pedidos anteriores para
                          calcular un promedio.
                        </p>
                      </div>
                    ) : null}
                    {historyError ? (
                      <p className="mt-1 text-sm text-destructive">
                        {historyError}
                      </p>
                    ) : null}
                  </div>
                </div>
              </section>
            ) : null}
            <div className="space-y-2">
              <Label htmlFor="internal-customer-notes">Notas generales</Label>
              <Textarea id="internal-customer-notes" name="customer_notes" value={customerNotes}
                onChange={(event) => setCustomerNotes(event.target.value)} maxLength={1000} rows={2} />
            </div>
            {stepMessage ? <p role="alert" className="text-sm font-medium text-destructive">{stepMessage}</p> : null}
            <div className="flex justify-end border-t pt-4">
              <Button
                type="button"
                className="min-h-12 w-full border-2 border-blue-800 bg-blue-700 px-6 text-base font-semibold text-white shadow-sm hover:bg-blue-800 sm:w-auto"
                onClick={() => {
                  if (!customerId) setStepMessage("Selecciona un cliente");
                  else if (!locationId) {
                    setStepMessage("Selecciona una ubicación");
                  } else if (!operationalDate) setStepMessage("Selecciona una fecha de entrega");
                  else {
                    setStepMessage("");
                    setStep(2);
                  }
                }}
              >
                Continuar a productos →
              </Button>
            </div>
          </div>

          <section
            className={step === 2 ? "space-y-3 pb-20 sm:pb-2" : "hidden"}
            aria-labelledby="order-products-title"
            data-product-order-table
          >
            {/* Sticky Action Toolbar on Desktop / Tablet */}
            <div className="sticky top-0 z-10 -mx-4 -mt-2 mb-2 flex flex-wrap items-center justify-between gap-3 border-b border-emerald-100 bg-white/95 px-4 py-2.5 backdrop-blur-xs sm:-mx-6 sm:px-6">
              <div className="min-w-0">
                <div className="flex items-center gap-2">
                  <span className="text-sm font-semibold text-emerald-950">
                    {lines.length} {lines.length === 1 ? "producto seleccionado" : "productos seleccionados"}
                  </span>
                  {lines.length > 0 ? (
                    <button
                      type="button"
                      onClick={resetProductSelection}
                      className="text-xs text-muted-foreground underline hover:text-destructive"
                    >
                      Limpiar
                    </button>
                  ) : null}
                </div>
                <p className="truncate text-xs text-muted-foreground">
                  {selectedCustomer?.label} · {operationalDate}
                </p>
              </div>

              <div className="flex flex-wrap items-center gap-2">
                <Dialog open={cartOpen} onOpenChange={setCartOpen}>
                  <DialogTrigger asChild>
                    <Button
                      type="button"
                      variant="outline"
                      size="sm"
                      aria-label={`Ver productos seleccionados: ${lines.length}`}
                      className="border-emerald-300 font-semibold text-emerald-900 hover:bg-emerald-50"
                    >
                      <ShoppingCart className="size-4" aria-hidden="true" />
                      <span>Ver seleccionados</span>
                      <span className="rounded-full bg-emerald-100 px-1.5 py-0.5 text-[11px] tabular-nums">
                        {lines.length}
                      </span>
                    </Button>
                  </DialogTrigger>
                  <DialogContent
                    showCloseButton={false}
                    onCloseAutoFocus={(event) => {
                      if (focusProductAfterCartCloseRef.current) {
                        event.preventDefault();
                        focusProductAfterCartCloseRef.current = false;
                      }
                    }}
                    className="fixed inset-x-0 bottom-0 left-0 top-auto z-50 flex h-[min(82dvh,44rem)] w-full max-w-none translate-x-0 translate-y-0 flex-col gap-0 overflow-hidden rounded-t-2xl border border-slate-200 bg-white p-0 shadow-2xl sm:inset-y-0 sm:left-auto sm:right-0 sm:top-0 sm:h-full sm:w-[min(32rem,100vw)] sm:max-w-none sm:rounded-l-2xl sm:rounded-tr-none sm:translate-x-0 sm:translate-y-0"
                  >
                    <DialogHeader className="shrink-0 border-b border-emerald-100 p-4 pr-14 sm:p-5 sm:pr-16">
                      <DialogTitle className="text-lg font-semibold text-emerald-950">
                        Carrito · Productos seleccionados
                      </DialogTitle>
                      <DialogDescription>
                        {lines.length} {lines.length === 1 ? "producto" : "productos"} · Orden alfabético
                      </DialogDescription>
                    </DialogHeader>
                    <Button
                      type="button"
                      variant="ghost"
                      size="icon-sm"
                      aria-label="Cerrar carrito"
                      className="absolute right-3 top-3"
                      onClick={() => setCartOpen(false)}
                    >
                      <X className="size-4" aria-hidden="true" />
                    </Button>
                    <div className="min-h-0 flex-1 overflow-y-auto overscroll-contain p-4 sm:p-5">
                      {selectedProductsList()}
                    </div>
                    <div className="shrink-0 border-t bg-white p-3 pb-[max(0.75rem,env(safe-area-inset-bottom))] sm:p-4">
                      <Button
                        type="button"
                        variant="outline"
                        className="w-full"
                        onClick={() => setCartOpen(false)}
                      >
                        Seguir seleccionando
                      </Button>
                    </div>
                  </DialogContent>
                </Dialog>
                <Button
                  type="button"
                  variant="outline"
                  size="sm"
                  className="border-slate-300 font-medium text-slate-700 hover:bg-slate-100"
                  onClick={() => setStep(1)}
                >
                  Volver
                </Button>
                <Button
                  type="submit"
                  className="hidden min-h-10 border-2 border-blue-800 bg-blue-700 px-4 font-semibold text-white shadow-sm hover:bg-blue-800 sm:inline-flex"
                  disabled={
                    resolvingUnit || lines.some(line=>!line.allowedUnitId) || pending ||
                    (!editing && !idempotencyKey) ||
                    !customerId ||
                    !locationId ||
                    !operationalDate ||
                    lines.length === 0
                  }
                >
                  <Send className="size-4" />
                  {pending
                    ? editing
                      ? "Guardando..."
                      : "Creando..."
                    : editing
                      ? "Guardar cambios"
                      : `Crear pedido (${lines.length})`}
                </Button>
              </div>
            </div>

            <div>
              <h3 id="order-products-title" className="font-medium text-slate-900">
                Productos
              </h3>
              <p className="mt-0.5 text-xs text-muted-foreground">
                Marca el producto y escribe su cantidad. Los sugeridos por pedidos anteriores aparecen primero.
              </p>
            </div>

            {/* Category Filter Chips */}
            <div
              className="flex items-center gap-1.5 overflow-x-auto pb-1.5 scrollbar-thin -mx-1 px-1 touch-pan-x"
              role="tablist"
              aria-label="Filtrar por categoría"
            >
              <button
                type="button"
                role="tab"
                aria-selected={selectedCategory === "all"}
                onClick={() => handleSelectCategory("all")}
                className={cn(
                  "inline-flex shrink-0 items-center gap-1.5 rounded-full px-3 py-1.5 text-xs font-semibold transition-colors min-h-[36px] sm:min-h-[30px]",
                  selectedCategory === "all"
                    ? "bg-emerald-700 text-white shadow-xs"
                    : "bg-slate-100 text-slate-700 hover:bg-slate-200 border border-slate-200/80",
                )}
              >
                Todas
                <span
                  className={cn(
                    "rounded-full px-1.5 py-0.2 text-[10px] font-bold",
                    selectedCategory === "all"
                      ? "bg-emerald-800 text-emerald-100"
                      : "bg-slate-200 text-slate-600",
                  )}
                >
                  {products.length}
                </span>
              </button>

              {categoryFilters.list.map((cat) => {
                const isActive = selectedCategory === cat.id;
                return (
                  <button
                    key={cat.id}
                    type="button"
                    role="tab"
                    aria-selected={isActive}
                    onClick={() => handleSelectCategory(cat.id)}
                    className={cn(
                      "inline-flex shrink-0 items-center gap-1.5 rounded-full px-3 py-1.5 text-xs font-semibold transition-colors min-h-[36px] sm:min-h-[30px]",
                      isActive
                        ? "bg-emerald-700 text-white shadow-xs"
                        : "bg-slate-100 text-slate-700 hover:bg-slate-200 border border-slate-200/80",
                    )}
                  >
                    {cat.name}
                    <span
                      className={cn(
                        "rounded-full px-1.5 py-0.2 text-[10px] font-bold",
                        isActive
                          ? "bg-emerald-800 text-emerald-100"
                          : "bg-slate-200 text-slate-600",
                      )}
                    >
                      {cat.count}
                    </span>
                  </button>
                );
              })}

              {categoryFilters.noneCount > 0 ? (
                <button
                  type="button"
                  role="tab"
                  aria-selected={selectedCategory === "none"}
                  onClick={() => handleSelectCategory("none")}
                  className={cn(
                    "inline-flex shrink-0 items-center gap-1.5 rounded-full px-3 py-1.5 text-xs font-semibold transition-colors min-h-[36px] sm:min-h-[30px]",
                    selectedCategory === "none"
                      ? "bg-emerald-700 text-white shadow-xs"
                      : "bg-slate-100 text-slate-700 hover:bg-slate-200 border border-slate-200/80",
                  )}
                >
                  Sin categoría
                  <span
                    className={cn(
                      "rounded-full px-1.5 py-0.2 text-[10px] font-bold",
                      selectedCategory === "none"
                        ? "bg-emerald-800 text-emerald-100"
                        : "bg-slate-200 text-slate-600",
                    )}
                  >
                    {categoryFilters.noneCount}
                  </span>
                </button>
              ) : null}
            </div>

            <div className="relative max-w-xl">
              <Search
                className="pointer-events-none absolute left-3 top-1/2 size-4 -translate-y-1/2 text-muted-foreground"
                aria-hidden
              />
              <Input
                type="search"
                value={productSearch}
                onChange={(event) => handleProductSearchChange(event.target.value)}
                onKeyDown={(event) => {
                  if (event.key === "Enter") event.preventDefault();
                }}
                placeholder="Buscar por producto o categoría"
                aria-label="Buscar en todos los productos"
                className="h-11 border-2 border-slate-300 bg-white pl-9 text-base focus-visible:border-blue-600"
              />
            </div>

            {selectionMessage ? (
              <p className="text-sm font-medium text-amber-800" role="status">
                {selectionMessage}
              </p>
            ) : null}

            <div
              ref={catalogScrollContainerRef}
              onScroll={handleCatalogScroll}
              className="max-h-[36rem] space-y-2 overflow-y-auto rounded-xl border p-2 overscroll-contain"
            >
              {catalogGroups.latest.length ? <h4 className="px-1 text-xs font-bold uppercase text-emerald-900">Sugeridos por pedidos anteriores</h4> : null}
              <div className="grid gap-2 md:grid-cols-2 xl:grid-cols-3">
                {catalogGroups.latest.map((product) => productRow(product.id))}
              </div>
              {catalogGroups.visibleAlphabetical.length ? <h4 className="px-1 text-xs font-bold uppercase text-slate-700">Otros productos</h4> : null}
              <div className="grid gap-2 md:grid-cols-2 xl:grid-cols-3">
                {catalogGroups.visibleAlphabetical.map((product) => productRow(product.id))}
              </div>
              {!catalogGroups.latest.length && !catalogGroups.visibleAlphabetical.length ? (
                <p className="p-6 text-center text-sm text-muted-foreground">No encontramos productos con esa búsqueda.</p>
              ) : null}

              {catalogGroups.visibleAlphabetical.length <
              catalogGroups.alphabetical.length ? (
                <div
                  ref={catalogSentinelRef}
                  className="py-3 text-center text-xs font-medium text-muted-foreground animate-pulse"
                >
                  Cargando más productos…
                </div>
              ) : null}
            </div>

            {/* Mobile Floating Bottom Bar */}
            <div className="fixed inset-x-0 bottom-0 z-30 border-t border-slate-200 bg-white/95 p-3 pb-[max(0.75rem,env(safe-area-inset-bottom))] shadow-lg backdrop-blur-xs sm:hidden">
              <div className="flex items-center justify-between gap-2">
                <div className="min-w-0 flex-1">
                  <p className="text-xs font-semibold text-slate-900 truncate">
                    {lines.length} {lines.length === 1 ? "producto" : "productos"}
                  </p>
                  <p className="text-[11px] text-muted-foreground truncate">
                    {selectedCustomer?.label}
                  </p>
                </div>
                <Button
                  type="submit"
                  className="min-h-10 shrink-0 border-2 border-blue-800 bg-blue-700 px-4 text-sm font-semibold text-white shadow-sm hover:bg-blue-800"
                  disabled={
                    resolvingUnit || lines.some(line=>!line.allowedUnitId) || pending ||
                    (!editing && !idempotencyKey) ||
                    !customerId ||
                    !locationId ||
                    !operationalDate ||
                    lines.length === 0
                  }
                >
                  <Send className="size-4" />
                  {pending
                    ? editing
                      ? "Guardando..."
                      : "Creando..."
                    : editing
                      ? "Guardar cambios"
                      : `Crear (${lines.length})`}
                </Button>
              </div>
            </div>
          </section>

          {unitError ? <p role="alert" className="text-sm text-amber-800">{unitError}</p> : null}
          {state.message ? (
            <div
              role={state.success ? "status" : "alert"}
              className={state.success && !editing
                ? "rounded-lg border-2 border-emerald-300 bg-emerald-50 px-5 py-4 text-emerald-900 shadow-sm"
                : `rounded-md p-3 text-sm ${state.success ? "bg-emerald-50 text-emerald-800" : "bg-destructive/5 text-destructive"}`}
            >
              {state.success && !editing ? (
                <p className="text-base font-bold">✓ Pedido creado correctamente</p>
              ) : null}
              <p className={state.success && !editing ? "mt-1 text-sm" : undefined}>
                {state.message}
                {state.reference ? ` Referencia: ${state.reference}` : ""}
              </p>
            </div>
          ) : null}

          {step === 2 ? <div className="flex flex-wrap items-center justify-between gap-2 border-t pt-3 text-sm">
            <span>{selectedCustomer?.label} · {operationalDate} · {lines.length} productos seleccionados</span>
            <Button type="button" variant="outline" className="border-2 border-blue-600 px-5 font-semibold text-blue-800 hover:bg-blue-50" onClick={() => setStep(1)}>Volver</Button>
          </div> : null}
          {step === 2 ? <Button
            type="submit"
            className="min-h-11 border-2 border-blue-800 bg-blue-700 px-5 font-semibold text-white hover:bg-blue-800"
            disabled={
              resolvingUnit || lines.some(line=>!line.allowedUnitId) || pending ||
              (!editing && !idempotencyKey) ||
              !customerId ||
              !locationId ||
              !operationalDate ||
              lines.length === 0
            }
          >
            <Send className="size-4" />
            {pending
              ? editing
                ? "Guardando..."
                : "Creando..."
              : editing
                ? "Guardar cambios"
                : `Crear pedido · ${lines.length} ${lines.length === 1 ? "producto" : "productos"}`}
          </Button> : null}
        </form>
      </CardContent>
    </Card>
  );
}
