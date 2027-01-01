"use server";

import { revalidatePath } from "next/cache";
import { redirect } from "next/navigation";
import { z } from "zod";

import { requireRoleAccess } from "@/lib/auth/session";
import { createSupabaseServerClient } from "@/lib/supabase/server";
import type { QbReceiptActionState } from "@/types/qb-receipts";

const initialFailure = (message: string): QbReceiptActionState => ({ success: false, message });

const uuidSchema = z.string().uuid();

const createDraftSchema = z.object({
  customerId: z.string().uuid(),
  orderIds: z.array(z.string().uuid()).min(1),
});

const lineFactorSchema = z.string().regex(/^\d+(?:\.\d{1,3})?$/)
  .refine((value) => Number(value) <= 1000, "Factor fuera de rango.");
const lineCostSchema = z.union([z.literal(""), z.string().regex(/^\d+(?:\.\d{1,8})?$/)
  .refine((value) => Number(value) <= 99999999, "Costo fuera de rango.")]);

const linePricingSchema = z.object({
  receiptId: z.string().uuid(),
  lines: z.array(z.object({
    lineId: z.string().uuid(),
    costBaseUnit: lineCostSchema,
    costTotalInput: z.preprocess(v => v === "" || v === undefined ? null : v, z.string().regex(/^\d+(?:\.\d{1,8})?$/).nullable()).optional().default(null),
    costBasis: z.enum(["commercial_unit", "actual_weight"]).nullable().optional().default(null),
    costRate: z.preprocess(v => v === "" || v === undefined ? null : v, z.string().regex(/^\d+(?:\.\d{1,8})?$/).nullable()).optional().default(null),
    costReferenceUnitId: z.preprocess(v => v === "" || v === undefined ? null : v, z.string().uuid().nullable()).optional().default(null),
    costReferenceUnitSymbol: z.preprocess(v => v === "" || v === undefined ? null : v, z.string().max(40).nullable()).optional().default(null),
    costReferenceFactorToKg: z.preprocess(v => v === "" || v === undefined ? null : v, z.coerce.number().finite().positive().nullable()).optional().default(null),
    costQuantity: z.preprocess(v => v === "" || v === undefined ? null : v, z.string().regex(/^\d+(?:\.\d{1,8})?$/).nullable()).optional().default(null),
    distanceFactorPercent: lineFactorSchema,
    exigencyFactorPercent: lineFactorSchema,
    weatherFactorPercent: lineFactorSchema,
    extraordinaryFactorPercent: lineFactorSchema,
    notes: z.string().max(500),
  })).min(1),
});

const nullableReceiptPriceSchema = z.preprocess((value) => {
  if (value === null || value === undefined) return null;
  if (typeof value === "string") {
    const trimmed = value.trim();
    if (!trimmed) return null;
    return Number(trimmed);
  }
  return value;
}, z.number().finite().positive().max(99999999).nullable());

const receiptLineUpdateSchema = z
  .object({
    lineId: z.string().uuid(),
    basePriceUsed: nullableReceiptPriceSchema,
    expectedBasePrice: nullableReceiptPriceSchema,
    saveAsNewBasePrice: z.coerce.boolean().optional().default(false),
    notes: z.string().max(500).optional().default(""),
  })
  .superRefine((line, context) => {
    if (line.basePriceUsed === null && line.saveAsNewBasePrice) {
      context.addIssue({
        code: "custom",
        path: ["saveAsNewBasePrice"],
        message: "Ingresa un precio positivo antes de guardarlo como precio base.",
      });
    }
    if (
      line.saveAsNewBasePrice
      && line.basePriceUsed !== null
      && Math.abs(line.basePriceUsed * 100 - Math.round(line.basePriceUsed * 100)) > 0.00000001
    ) {
      context.addIssue({
        code: "custom",
        path: ["basePriceUsed"],
        message: "El precio base admite como máximo dos decimales.",
      });
    }
  });

const receiptFactorSchema = z.preprocess(
  (value) =>
    typeof value === "string" && value.trim() === "" ? Number.NaN : value,
  z.coerce
    .number()
    .finite()
    .min(0)
    .max(1000)
    .refine(
      (value) => Number.isInteger(value),
      "Cada porcentaje debe ser un número entero.",
    ),
);

const updateDraftSchema = z.object({
  receiptId: z.string().uuid(),
  distanceFactorPercent: receiptFactorSchema,
  exigencyFactorPercent: receiptFactorSchema,
  weatherFactorPercent: receiptFactorSchema,
  extraordinaryFactorPercent: receiptFactorSchema,
  visibleNote: z.string().max(1000).optional().default(""),
  internalNotes: z.string().max(1500).optional().default(""),
  lines: z.array(receiptLineUpdateSchema).optional().default([]),
});

const manualTrackingSchema = z.object({
  receiptId: z.string().uuid(),
  receiptSent: z.enum(["true", "false"]).transform((value) => value === "true"),
  paymentStatus: z.enum(["pendiente", "pagado", "cobrado"]),
});

const nullablePurchaseCostSchema = z.preprocess((value) => {
  if (value === null || value === undefined) return null;
  if (typeof value === "string") {
    const trimmed = value.trim();
    if (!trimmed) return null;
    return Number(trimmed);
  }
  return value;
}, z.number().finite().nonnegative().max(999999999999.99).nullable());

const purchaseCostLineSchema = z
  .object({
    lineId: z.string().uuid(),
    purchaseCostTotal: nullablePurchaseCostSchema,
    referenceUnitId: z.preprocess(
      (value) => (typeof value === "string" && !value.trim() ? null : value),
      z.string().uuid().nullable(),
    ),
    referenceValue: nullablePurchaseCostSchema,
  })
  .superRefine((line, context) => {
    if ((line.referenceUnitId === null) !== (line.referenceValue === null)) {
      context.addIssue({
        code: "custom",
        path: ["referenceValue"],
        message: "Elige la unidad e ingresa su costo de comparación.",
      });
    }
  });

const purchaseCostsSchema = z.object({
  receiptId: z.string().uuid(),
  lines: z.array(purchaseCostLineSchema),
});

function errorMessage(error: unknown, fallback: string) {
  if (error && typeof error === "object" && "message" in error) {
    const message = String((error as { message?: unknown }).message ?? "").trim();
    if (message) return message;
  }

  return fallback;
}

function receiptUpdateErrorMessage(error: unknown) {
  const message = errorMessage(error, "No se pudo actualizar el recibo QB.");
  const messages: Record<string, string> = {
    QB_PRICE_CONCURRENT_CHANGE: "El precio base cambió mientras editabas. Actualiza la página y revisa el precio antes de volver a guardarlo.",
    QB_PRICE_INVALID: "El precio base debe ser positivo y tener como máximo dos decimales.",
    QB_PRICE_PRODUCT_INACTIVE: "No se puede guardar un precio base para un producto inactivo.",
    QB_PRICE_UNIT_INVALID: "La unidad configurada no permite guardar este precio como precio base.",
    QB_PRICE_ADMIN_REQUIRED: "Solo un administrador puede cambiar precios base.",
  };
  const code = Object.keys(messages).find((candidate) => message.includes(candidate));
  return code ? messages[code] : message;
}

async function getSupabaseOrState() {
  const auth = await requireRoleAccess("/recibos");
  if (auth.user.role !== "administrador") {
    return { state: initialFailure("Solo Administración puede modificar recibos.") };
  }
  const supabase = await createSupabaseServerClient();
  if (!supabase) return { state: initialFailure("Faltan variables publicas de Supabase.") };
  return { supabase };
}

export async function resolveQbDraftSaleTariffsAction(
  _previous: QbReceiptActionState,
  formData: FormData,
): Promise<QbReceiptActionState> {
  const receiptId = uuidSchema.safeParse(formData.get("receipt_id"));
  if (!receiptId.success) return initialFailure("Recibo inválido.");
  const { supabase, state } = await getSupabaseOrState();
  if (!supabase) return state;
  const { data, error } = await supabase.rpc("resolve_qb_draft_sale_tariffs", {
    p_receipt_id: receiptId.data,
  });
  if (error) return initialFailure("No se pudieron aplicar las tarifas al borrador.");
  revalidatePath("/recibos");
  revalidatePath(`/recibos/${receiptId.data}`);
  return {
    success: true,
    message: Number(data) > 0
      ? `Tarifas aplicadas a ${data} línea(s).`
      : "El catálogo no tiene tarifas compatibles para las líneas pendientes.",
  };
}

export async function createQbReceiptDraftAction(
  _previous: QbReceiptActionState,
  formData: FormData,
): Promise<QbReceiptActionState> {
  await requireRoleAccess("/recibos");

  let orderIds: unknown;
  try {
    orderIds = JSON.parse(String(formData.get("order_ids") ?? "[]"));
  } catch {
    return initialFailure("Seleccion de pedidos invalida.");
  }

  const parsed = createDraftSchema.safeParse({
    customerId: formData.get("customer_id"),
    orderIds,
  });

  if (!parsed.success) {
    return initialFailure("Selecciona un cliente y al menos un pedido entregado.");
  }

  const { supabase, state } = await getSupabaseOrState();
  if (!supabase) return state;

  const { data, error } = await supabase.rpc("create_qb_receipt_line_draft", {
    p_customer_account_id: parsed.data.customerId,
    p_order_ids: parsed.data.orderIds,
  });

  if (error) {
    return initialFailure(errorMessage(error, "No se pudo crear el recibo QB."));
  }

  revalidatePath("/recibos");
  if (typeof data === "string") {
    redirect(`/recibos?section=borradores#receipt-${data}`);
  }
  return {
    success: true,
    message: "Recibo QB creado en borrador.",
    receiptId: typeof data === "string" ? data : undefined,
  };
}

export async function setQbReceiptLinePricingAction(
  _previous: QbReceiptActionState,
  formData: FormData,
): Promise<QbReceiptActionState> {
  await requireRoleAccess("/recibos");
  let lines: unknown;
  try { lines = JSON.parse(String(formData.get("lines") ?? "[]")); }
  catch { return initialFailure("Líneas inválidas."); }
  const parsed = linePricingSchema.safeParse({ receiptId: formData.get("receipt_id"), lines });
  if (!parsed.success) return initialFailure("Revisa costos y porcentajes por producto.");
  const { supabase, state } = await getSupabaseOrState();
  if (!supabase) return state;
  const { error } = await supabase.rpc("set_qb_receipt_line_pricing", {
    p_receipt_id: parsed.data.receiptId,
    p_lines: parsed.data.lines.map((line) => ({
      line_id: line.lineId,
      cost_base_unit: line.costBaseUnit === "" ? null : line.costBaseUnit,
      cost_total_input: line.costTotalInput,
      cost_basis: line.costBasis,
      cost_rate: line.costRate,
      cost_reference_unit_id: line.costReferenceUnitId,
      cost_reference_unit_symbol: line.costReferenceUnitSymbol,
      cost_reference_factor_to_kg: line.costReferenceFactorToKg,
      cost_quantity: line.costQuantity,
      distance_factor_percent: line.distanceFactorPercent,
      exigency_factor_percent: line.exigencyFactorPercent,
      weather_factor_percent: line.weatherFactorPercent,
      extraordinary_factor_percent: line.extraordinaryFactorPercent,
      notes: line.notes,
    })),
  });
  if (error) return initialFailure(errorMessage(error, "No se pudieron guardar las líneas."));
  revalidatePath("/recibos");
  revalidatePath(`/recibos/${parsed.data.receiptId}`);
  return { success: true, message: "Productos y factores guardados." };
}

export async function refreshQbDraftReceiptCostsAction(
  _previous: QbReceiptActionState,
  formData: FormData,
): Promise<QbReceiptActionState> {
  await requireRoleAccess("/recibos");
  const receiptId = uuidSchema.safeParse(formData.get("receipt_id"));
  if (!receiptId.success) return initialFailure("Recibo inválido.");
  const { supabase, state } = await getSupabaseOrState();
  if (!supabase) return state;
  const { data, error } = await supabase.rpc("refresh_qb_draft_receipt_costs", {
    p_receipt_id: receiptId.data,
  });
  if (error) return initialFailure(errorMessage(error, "No se pudieron actualizar los costos del borrador."));
  revalidatePath("/recibos");
  revalidatePath(`/recibos/${receiptId.data}`);
  const count = Number(data ?? 0);
  return {
    success: true,
    message: count > 0
      ? `Se actualizaron ${count} línea(s) pendiente(s) con FIFO o compras válidas del mismo día.`
      : "No se encontraron compras confirmadas ni consumos FIFO nuevos para las líneas pendientes.",
  };
}

export async function overrideQbReceiptFifoCostAction(
  _previous: QbReceiptActionState,
  formData: FormData,
): Promise<QbReceiptActionState> {
  await requireRoleAccess("/recibos");
  const parsed = z.object({
    receiptId: uuidSchema,
    lineId: uuidSchema,
    newCost: z.string().regex(/^\d+(?:\.\d{1,8})?$/),
    reason: z.string().trim().min(3).max(500),
  }).safeParse({
    receiptId: formData.get("receipt_id"),
    lineId: formData.get("line_id"),
    newCost: formData.get("new_cost"),
    reason: formData.get("reason"),
  });
  if (!parsed.success) {
    return initialFailure("Indica una tarifa de costo válida y un motivo de corrección (mínimo 3 caracteres).");
  }
  const { supabase, state } = await getSupabaseOrState();
  if (!supabase) return state;
  const { receiptId, lineId, newCost, reason } = parsed.data;
  const { error } = await supabase.rpc("override_qb_receipt_fifo_cost", {
    p_receipt_id: receiptId,
    p_line_id: lineId,
    p_new_cost: Number(newCost),
    p_reason: reason,
  });
  if (error) {
    return initialFailure(errorMessage(error, "No se pudo registrar la corrección excepcional del costo FIFO."));
  }
  revalidatePath("/recibos");
  revalidatePath(`/recibos/${receiptId}`);
  return { success: true, message: "Corrección excepcional de costo FIFO guardada con auditoría." };
}

export async function reviewQbLegacyReceiptCostAction(
  _previous: QbReceiptActionState,
  formData: FormData,
): Promise<QbReceiptActionState> {
  await requireRoleAccess("/recibos");
  const parsed = z.object({
    receiptId: uuidSchema,
    lineId: uuidSchema,
    cost: z.string().regex(/^\d+(?:\.\d{1,8})?$/),
    oldCost: z.string().regex(/^\d+(?:\.\d{1,8})?$/),
    oldSale: z.string().regex(/^\d+(?:\.\d{1,8})?$/),
    tariff: z.string().regex(/^\d+(?:\.\d{1,8})?$/),
    reason: z.string().trim().min(3).max(500),
    confirmed: z.literal("on"),
  }).safeParse(Object.fromEntries(formData));
  if (!parsed.success) return initialFailure("Revisa el costo, el motivo y confirma la diferencia.");
  const { supabase, state } = await getSupabaseOrState();
  if (!supabase) return state;
  const { receiptId, lineId, cost, oldCost, oldSale, tariff, reason } = parsed.data;
  const { error } = await supabase.rpc("review_qb_legacy_receipt_cost", {
    p_receipt_id: receiptId, p_line_id: lineId, p_expected_cost: oldCost,
    p_expected_sale: oldSale, p_new_cost: cost, p_approved_tariff: tariff, p_reason: reason,
  });
  if (error) return initialFailure(errorMessage(error, "No se pudo corregir el costo del borrador."));
  revalidatePath("/recibos");
  revalidatePath('/recibos/' + receiptId);
  return { success: true, message: "Corrección guardada en el borrador con su motivo." };
}

export async function updateQbReceiptDraftAction(
  _previous: QbReceiptActionState,
  formData: FormData,
): Promise<QbReceiptActionState> {
  await requireRoleAccess("/recibos");

  let lines: unknown;
  try {
    lines = JSON.parse(String(formData.get("lines") ?? "[]"));
  } catch {
    return initialFailure("Lineas de recibo invalidas.");
  }

  const parsed = updateDraftSchema.safeParse({
    receiptId: formData.get("receipt_id"),
    distanceFactorPercent: formData.get("distance_factor_percent"),
    exigencyFactorPercent: formData.get("exigency_factor_percent"),
    weatherFactorPercent: formData.get("weather_factor_percent"),
    extraordinaryFactorPercent: formData.get("extraordinary_factor_percent"),
    visibleNote: formData.get("visible_note"),
    internalNotes: formData.get("internal_notes"),
    lines,
  });

  if (!parsed.success) {
    return initialFailure(
      "El precio debe ser un número positivo válido o quedar pendiente. Cada porcentaje debe ser un número entero entre 0% y 1000%.",
    );
  }

  const { supabase, state } = await getSupabaseOrState();
  if (!supabase) return state;


  const { error } = await supabase.rpc("update_qb_receipt_draft", {
    p_receipt_id: parsed.data.receiptId,
    p_distance_factor_percent: parsed.data.distanceFactorPercent,
    p_exigency_factor_percent: parsed.data.exigencyFactorPercent,
    p_weather_factor_percent: parsed.data.weatherFactorPercent,
    p_extraordinary_factor_percent: parsed.data.extraordinaryFactorPercent,
    p_visible_note: parsed.data.visibleNote,
    p_internal_notes: parsed.data.internalNotes,
    p_lines: parsed.data.lines.map((line) => ({
      line_id: line.lineId,
      base_price_used: line.basePriceUsed,
      expected_base_price: line.expectedBasePrice,
      save_as_new_base_price: line.saveAsNewBasePrice,
      notes: line.notes,
    })),
  });

  if (error) {
    return initialFailure(receiptUpdateErrorMessage(error));
  }

  revalidatePath("/recibos");
  revalidatePath(`/recibos/${parsed.data.receiptId}`);
  return { success: true, message: "Recibo QB actualizado." };
}

export async function emitQbReceiptAction(
  _previous: QbReceiptActionState,
  formData: FormData,
): Promise<QbReceiptActionState> {
  await requireRoleAccess("/recibos");

  const receiptId = uuidSchema.safeParse(formData.get("receipt_id"));
  if (!receiptId.success) return initialFailure("Recibo QB invalido.");

  const { supabase, state } = await getSupabaseOrState();
  if (!supabase) return state;

  const { error } = await supabase.rpc("emit_qb_receipt", {
    p_receipt_id: receiptId.data,
  });

  if (error) {
    return initialFailure(errorMessage(error, "No se pudo emitir el recibo QB."));
  }

  revalidatePath("/recibos");
  revalidatePath(`/recibos/${receiptId.data}`);
  return { success: true, message: "Recibo QB emitido." };
}

export async function voidQbReceiptAction(
  _previous: QbReceiptActionState,
  formData: FormData,
): Promise<QbReceiptActionState> {
  await requireRoleAccess("/recibos");

  const receiptId = uuidSchema.safeParse(formData.get("receipt_id"));
  const reason = z.string().max(500).optional().safeParse(formData.get("reason") ?? "");

  if (!receiptId.success || !reason.success) {
    return initialFailure("Datos de anulacion invalidos.");
  }

  const { supabase, state } = await getSupabaseOrState();
  if (!supabase) return state;

  const { error } = await supabase.rpc("void_qb_receipt", {
    p_receipt_id: receiptId.data,
    p_reason: reason.data,
  });

  if (error) {
    return initialFailure(errorMessage(error, "No se pudo anular el recibo QB."));
  }

  revalidatePath("/recibos");
  revalidatePath(`/recibos/${receiptId.data}`);
  return { success: true, message: "Recibo QB anulado." };
}

export async function setQbReceiptManualTrackingAction(
  _previous: QbReceiptActionState,
  formData: FormData,
): Promise<QbReceiptActionState> {
  await requireRoleAccess("/recibos");

  const parsed = manualTrackingSchema.safeParse({
    receiptId: formData.get("receipt_id"),
    receiptSent: formData.get("receipt_sent"),
    paymentStatus: formData.get("payment_status"),
  });
  if (!parsed.success) {
    return initialFailure("Control manual del recibo inválido.");
  }

  const { supabase, state } = await getSupabaseOrState();
  if (!supabase) return state;

  const { error } = await supabase.rpc("set_qb_receipt_manual_tracking", {
    p_receipt_id: parsed.data.receiptId,
    p_receipt_sent: parsed.data.receiptSent,
    p_payment_status: parsed.data.paymentStatus,
  });
  if (error) {
    return initialFailure(
      errorMessage(error, "No se pudo actualizar el control manual del recibo."),
    );
  }

  revalidatePath("/recibos");
  revalidatePath(`/recibos/${parsed.data.receiptId}`);
  return { success: true, message: "Control manual actualizado." };
}

export async function setQbReceiptPurchaseCostsAction(
  _previous: QbReceiptActionState,
  formData: FormData,
): Promise<QbReceiptActionState> {
  const auth = await requireRoleAccess("/recibos");
  if (auth.user.role !== "administrador") {
    return initialFailure("Solo Administración puede consultar y modificar costos totales de compra.");
  }

  let lines: unknown;
  try {
    lines = JSON.parse(String(formData.get("lines") ?? "[]"));
  } catch {
    return initialFailure("Los costos de compra no tienen un formato válido.");
  }

  const parsed = purchaseCostsSchema.safeParse({
    receiptId: formData.get("receipt_id"),
    lines,
  });
  if (!parsed.success) {
    return initialFailure(
      "Revisa los costos. La unidad de comparación y su valor deben completarse juntos.",
    );
  }

  const { supabase, state } = await getSupabaseOrState();
  if (!supabase) return state;

  const { error } = await supabase.rpc("set_qb_receipt_purchase_costs", {
    p_receipt_id: parsed.data.receiptId,
    p_lines: parsed.data.lines.map((line) => ({
      line_id: line.lineId,
      purchase_cost_total: line.purchaseCostTotal,
      reference_unit_id: line.referenceUnitId,
      reference_value: line.referenceValue,
    })),
  });
  if (error) {
    return initialFailure(
      errorMessage(error, "No se pudieron guardar los costos de compra."),
    );
  }

  revalidatePath("/recibos");
  revalidatePath(`/recibos/${parsed.data.receiptId}`);
  return {
    success: true,
    message: "Costos de compra guardados para administración.",
  };
}

export async function resolveQbReceiptPresentationTariffAction(
  _previous: QbReceiptActionState,
  formData: FormData,
): Promise<QbReceiptActionState> {
  const { user } = await requireRoleAccess("/recibos");
  if (user.role !== "administrador") return initialFailure("Se requiere acceso de administrador.");
  const fields = z.object({
    line_id: z.uuid(),
    receipt_id: z.uuid(),
    amount: z.string().regex(/^\d{1,10}(?:\.\d{1,4})?$/),
    reason: z.string().trim().min(3).max(500),
  }).safeParse(Object.fromEntries(formData));
  if (!fields.success) return initialFailure("Ingresa la tarifa aprobada y el motivo.");
  const { supabase, state } = await getSupabaseOrState();
  if (!supabase) return state;
  const { error } = await supabase.rpc("resolve_qb_receipt_presentation_tariff", {
    p_line_id: fields.data.line_id,
    p_amount: Number(fields.data.amount),
    p_reason: fields.data.reason,
  });
  if (error) return initialFailure(error.message);
  revalidatePath("/recibos");
  revalidatePath(`/recibos/${fields.data.receipt_id}`);
  return { success: true, message: "Tarifa aprobada para este pedido." };
}
