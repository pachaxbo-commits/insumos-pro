"use server";

import { revalidatePath } from "next/cache";
import { z } from "zod";

import { requireRoleAccess } from "@/lib/auth/session";
import { parseInternalOrderFormData } from "@/lib/qb-orders/internal-order-input";
import { createSupabaseServerClient } from "@/lib/supabase/server";
import type { QbOrderActionState } from "@/types/qb-orders";

const actionState = (
  success: boolean,
  message: string,
  refreshRequired = false,
): QbOrderActionState => ({
  success,
  message,
  refreshRequired,
});

const uuidSchema = z.string().uuid();
const MAX_EDITABLE_ORDER_ITEMS = 30;
const updateOrderTargetSchema = z.object({
  orderId: z.string().uuid(),
  expectedUpdatedAt: z.string().trim().min(1),
});

const preparationLineSchema = z.object({
  orderItemId: z.string().uuid(),
  status: z.enum(["completo", "parcial", "no_disponible"]),
  actualAllowedUnitId: z.string().uuid().optional().nullable(),
  actualQuantity: z.coerce.number().min(0).max(10000).optional().default(0),
  notes: z.string().max(500).optional().default(""),
});

const savePreparationSchema = z.object({
  orderId: z.string().uuid(),
  expectedUpdatedAt: z.string().trim().min(1),
  internalNotes: z.string().max(1200).optional().default(""),
  markPrepared: z.coerce.boolean().optional().default(true),
  items: z.array(preparationLineSchema).min(1),
});

async function getSupabaseOrState() {
  const supabase = await createSupabaseServerClient();
  if (!supabase)
    return {
      state: actionState(false, "Faltan variables publicas de Supabase."),
    };
  return { supabase };
}

function errorMessage(error: unknown, fallback: string) {
  if (error && typeof error === "object" && "message" in error) {
    const message = String(
      (error as { message?: unknown }).message ?? "",
    ).trim();
    if (message) return message;
  }

  return fallback;
}

function orderMutationErrorState(error: unknown, fallback: string) {
  const message = errorMessage(error, fallback);
  const normalized = message.toLocaleLowerCase("es");
  const code =
    error && typeof error === "object" && "code" in error
      ? String(error.code)
      : "";
  const conflictSignals = [
    "ya fue",
    "ya tiene",
    "solo se puede",
    "solo se pueden",
    "no puede entrar",
    "no se puede editar",
    "no encontrado",
    "no preparada",
  ];

  if (message.includes("QB_STOCK_INSUFFICIENT:")) {
    return actionState(
      false,
      message.replace(/^.*QB_STOCK_INSUFFICIENT:\s*/, "Stock insuficiente. "),
      true,
    );
  }

  if (
    code === "40001" ||
    normalized.includes("cambió en otro dispositivo") ||
    conflictSignals.some((signal) => normalized.includes(signal))
  ) {
    return actionState(
      false,
      "El pedido cambió en otro dispositivo. Actualiza la vista antes de continuar.",
      true,
    );
  }

  return actionState(false, message);
}

function internalOrderRpcErrorMessage(error: unknown) {
  const message =
    error && typeof error === "object" && "message" in error
      ? String((error as { message?: unknown }).message ?? "")
      : "";

  if (message.includes("QB_ORDER_CREATE_IDEMPOTENCY_CONFLICT")) {
    return "Este envío ya se usó con otros datos. Revisa Pedidos antes de iniciar un nuevo envío.";
  }
  if (message.includes("QB_ORDER_CREATE_LEGACY_REPLAY_REQUIRES_REFRESH")) {
    return "Este envío ya tiene un registro anterior. Revisa Pedidos antes de volver a enviarlo.";
  }
  if (message.includes("QB17_AMOUNT_UNAVAILABLE")) {
    return "El producto no está disponible para pedidos por importe.";
  }
  if (
    message.includes("QB17_INVALID_AMOUNT") ||
    message.includes("QB17_AMOUNT_TOO_SMALL_OR_LARGE")
  ) {
    return "Ingresa un importe válido.";
  }

  return "No pudimos crear el pedido. Revisa los datos e inténtalo nuevamente.";
}

function internalOrderResultMessage(resultCode: string) {
  switch (resultCode) {
    case "invalid_customer":
      return "Selecciona un cliente activo.";
    case "invalid_location":
      return "Selecciona una ubicación activa del cliente.";
    case "product_unavailable":
      return "Uno de los productos ya no está disponible.";
    case "invalid_unit":
      return "Selecciona una unidad permitida para cada producto.";
    case "invalid_quantity":
      return "Ingresa una cantidad válida.";
    case "unsupported_amount_mode":
      return "El producto no está disponible para pedidos por importe.";
    case "duplicate_product":
      return "No repitas un producto en el mismo pedido.";
    case "invalid_contact":
      return "Revisa los datos del cliente sin cuenta.";
    case "invalid_operational_date":
      return "Selecciona una fecha de entrega válida, desde hoy en adelante.";
    default:
      return "No pudimos crear el pedido. Revisa los datos e inténtalo nuevamente.";
  }
}

export async function createQbInternalOrderAction(
  _previous: QbOrderActionState,
  formData: FormData,
): Promise<QbOrderActionState> {
  const auth = await requireRoleAccess("/pedidos");
  if (auth.user.role !== "administrador" && auth.user.role !== "supervisor") {
    return actionState(
      false,
      "No tienes permiso para crear pedidos internos.",
    );
  }

  const parsed = parseInternalOrderFormData(formData);

  if (!parsed.success) {
    return actionState(
      false,
      parsed.error.issues[0]?.message ?? "Revisa el pedido.",
    );
  }

  const { supabase } = await getSupabaseOrState();
  if (!supabase) {
    return actionState(
      false,
      "No pudimos crear el pedido en este momento. Inténtalo nuevamente.",
    );
  }

  const { data, error } = await supabase.rpc(
    "create_qb17_internal_catalog_order_with_date",
    {
      p_order_mode: "registered",
      p_customer_account_id: parsed.data.customerAccountId,
      p_customer_location_id: parsed.data.customerLocationId,
      p_business_name: parsed.data.businessName || null,
      p_full_name: parsed.data.responsibleName || null,
      p_phone: parsed.data.phone || null,
      p_email: parsed.data.email || null,
      p_address: parsed.data.address || null,
      p_location_label: parsed.data.locationLabel || null,
      p_location_reference: parsed.data.locationReference || null,
      p_customer_notes: parsed.data.customerNotes || null,
      p_operational_date: parsed.data.operationalDate,
      p_items: parsed.data.items.map((item) => ({
        product_id: item.productId,
        input_mode: "quantity",
        allowed_unit_id: item.allowedUnitId,
        quantity: item.quantity,
        notes: item.notes || null,
      })),
      p_idempotency_key: parsed.data.idempotencyKey,
    },
  );

  if (error) {
    return actionState(false, internalOrderRpcErrorMessage(error));
  }

  const results = (data ?? []) as Array<{
    created_order_id: string | null;
    order_reference: string | null;
    result_code: string;
  }>;
  if (!results.length) {
    return actionState(false, internalOrderResultMessage(""));
  }

  const createdOrders: Array<{ id: string; reference: string; resultCode: string }> = [];
  for (const result of results) {
    if (!["created", "already_created"].includes(result.result_code)) {
      return actionState(false, internalOrderResultMessage(result.result_code));
    }

    const orderId = uuidSchema.safeParse(result.created_order_id);
    const reference = result.order_reference?.trim();
    if (!orderId.success || !reference) {
      return actionState(
        false,
        "No pudimos confirmar la creación del pedido. Inténtalo nuevamente sin cambiar los datos.",
      );
    }
    createdOrders.push({ id: orderId.data, reference, resultCode: result.result_code });
  }

  revalidatePath("/pedidos");
  revalidatePath("/matriz-operativa");
  const alreadyCreated = createdOrders.every(
    (order) => order.resultCode === "already_created",
  );
  return {
    success: true,
    message: alreadyCreated
      ? "El pedido ya había sido recibido."
      : createdOrders.length > 1
        ? `Pedido creado en ${createdOrders.length} partes para entrega el ${parsed.data.operationalDate} y enviado a preparación.`
        : `Pedido creado para entrega el ${parsed.data.operationalDate} y enviado a preparación.`,
    reference: createdOrders.map((order) => order.reference).join(", "),
    orderId: createdOrders[0].id,
  };
}

export async function updateQbInternalOrderAction(
  _previous: QbOrderActionState,
  formData: FormData,
): Promise<QbOrderActionState> {
  const auth = await requireRoleAccess("/pedidos");
  if (auth.user.role !== "administrador") {
    return actionState(false, "No tienes permiso para editar pedidos.");
  }

  const target = updateOrderTargetSchema.safeParse({
    orderId: formData.get("order_id"),
    expectedUpdatedAt: formData.get("expected_updated_at"),
  });
  const parsed = parseInternalOrderFormData(formData);
  if (!target.success || !parsed.success) {
    return actionState(
      false,
      parsed.success
        ? "El pedido que intentas editar no es válido."
        : (parsed.error.issues[0]?.message ?? "Revisa el pedido."),
    );
  }
  const { supabase } = await getSupabaseOrState();
  if (!supabase) {
    return actionState(false, "No pudimos editar el pedido en este momento.");
  }

  const { data: preparation, error: preparationLookupError } = await supabase
    .from("qb_order_preparations")
    .select("id,status")
    .eq("order_id", target.data.orderId)
    .order("created_at", { ascending: false })
    .limit(1)
    .maybeSingle();
  if (preparationLookupError) {
    return actionState(false, "No pudimos comprobar el estado de Preparación. Recarga e inténtalo nuevamente.");
  }

  if (preparation) {
    if (parsed.data.items.length > 100) {
      return actionState(false, "Un pedido editable admite hasta 100 productos.");
    }
    const reason = String(formData.get("edit_reason") ?? "").trim();
    if (reason.length < 3 || reason.length > 500) {
      return actionState(false, "Indica un motivo de 3 a 500 caracteres para modificar un pedido en Preparación.");
    }
    if (parsed.data.items.some((item) => item.orderItemId && item.expectedVersion === undefined)) {
      return actionState(false, "Falta la versión de una línea del pedido. Recarga antes de guardar.", true);
    }
    const { error } = await supabase.rpc("admin_update_qb_internal_order_after_preparation", {
      p_order_id: target.data.orderId,
      p_expected_updated_at: target.data.expectedUpdatedAt,
      p_operational_date: parsed.data.operationalDate,
      p_customer_notes: parsed.data.customerNotes || null,
      p_reason: reason,
      p_items: parsed.data.items.map((item) => ({
        order_item_id: item.orderItemId ?? null,
        expected_version: item.expectedVersion ?? null,
        product_id: item.productId,
        allowed_unit_id: item.allowedUnitId,
        quantity: item.quantity,
        notes: item.notes || null,
      })),
      p_idempotency_key: String(formData.get("idempotency_key") ?? ""),
    });
    if (error) {
      const message = errorMessage(error, "No pudimos modificar el pedido en Preparación.");
      if (message.includes("QB_ORDER_EDIT_CONFLICT") || message.includes("QB_ORDER_EDIT_IDEMPOTENCY_CONFLICT")) {
        return actionState(false, "El pedido cambió en otro dispositivo. Recarga para revisar las cantidades actuales.", true);
      }
      if (message.includes("QB_ORDER_LINE_ALREADY_DELIVERED")) {
        return actionState(false, "Una de las líneas ya tiene entrega confirmada y no se puede modificar.", true);
      }
      if (message.includes("QB_ORDER_ALREADY_DELIVERED")) {
        return actionState(false, "El pedido ya fue entregado y no puede editarse. Registra una ampliación como pedido nuevo.", true);
      }
      if (message.includes("QB_ORDER_DATE_LOCKED_AFTER_PREPARATION")) {
        return actionState(false, "La fecha operativa no se puede cambiar después de iniciar Preparación.", true);
      }
      return actionState(false, message);
    }
    revalidatePath("/pedidos");
    revalidatePath("/matriz-operativa");
    return { ...actionState(true, "Cambios guardados. Las líneas modificadas deben revisarse nuevamente."), orderId: target.data.orderId };
  }

  if (parsed.data.items.length > MAX_EDITABLE_ORDER_ITEMS) {
    return actionState(
      false,
      `Un pedido editable antes de Preparación admite hasta ${MAX_EDITABLE_ORDER_ITEMS} productos.`,
    );
  }

  const { data, error } = await supabase.rpc(
    "admin_update_qb_internal_order",
    {
      p_order_id: target.data.orderId,
      p_expected_updated_at: target.data.expectedUpdatedAt,
      p_customer_notes: parsed.data.customerNotes || null,
      p_operational_date: parsed.data.operationalDate,
      p_items: parsed.data.items.map((item) => ({
        product_id: item.productId,
        allowed_unit_id: item.allowedUnitId,
        quantity: item.quantity,
        notes: item.notes || null,
      })),
    },
  );

  if (error) {
    const message = errorMessage(error, "No pudimos editar el pedido.");
    if (
      message.includes("QB_ORDER_EDIT_CONFLICT") ||
      message.includes("QB_ORDER_EDIT_STARTED")
    ) {
      return actionState(
        false,
        message.includes("QB_ORDER_EDIT_STARTED")
          ? "El pedido ya inició preparación y no admite una edición completa."
          : "El pedido cambió en otro dispositivo. Actualiza la página.",
        true,
      );
    }
    return actionState(false, message);
  }

  revalidatePath("/pedidos");
  revalidatePath("/matriz-operativa");
  return {
    ...actionState(true, "Pedido actualizado correctamente."),
    orderId:
      data && typeof data === "object" && "id" in data
        ? String(data.id)
        : target.data.orderId,
  };
}

export async function startQbOrderPreparationAction(
  _previous: QbOrderActionState,
  formData: FormData,
): Promise<QbOrderActionState> {
  await requireRoleAccess("/pedidos");

  const orderId = uuidSchema.safeParse(formData.get("order_id"));
  if (!orderId.success) return actionState(false, "Pedido QB invalido.");

  const { supabase, state } = await getSupabaseOrState();
  if (!supabase) return state;

  const { error } = await supabase.rpc("start_qb_order_preparation_versioned", {
    p_order_id: orderId.data,
    p_expected_updated_at: formData.get("expected_updated_at"),
  });

  if (error) {
    return orderMutationErrorState(
      error,
      "No se pudo iniciar la preparación QB.",
    );
  }

  revalidatePath("/pedidos");
  return actionState(true, "Preparacion QB iniciada.");
}

export async function saveQbOrderPreparationAction(
  _previous: QbOrderActionState,
  formData: FormData,
): Promise<QbOrderActionState> {
  await requireRoleAccess("/pedidos");

  let items: unknown;
  try {
    items = JSON.parse(String(formData.get("items") ?? "[]"));
  } catch {
    return actionState(false, "Items de preparacion invalidos.");
  }

  const parsed = savePreparationSchema.safeParse({
    orderId: formData.get("order_id"),
    expectedUpdatedAt: formData.get("expected_updated_at"),
    internalNotes: formData.get("internal_notes"),
    markPrepared: formData.get("mark_prepared") !== "false",
    items,
  });

  if (!parsed.success) {
    return actionState(
      false,
      "Revisa cantidades, estados y unidades de preparacion.",
    );
  }

  const { supabase, state } = await getSupabaseOrState();
  if (!supabase) return state;

  const { error } = await supabase.rpc("save_qb_order_preparation_versioned", {
    p_order_id: parsed.data.orderId,
    p_expected_updated_at: parsed.data.expectedUpdatedAt,
    p_items: parsed.data.items.map((item) => ({
      order_item_id: item.orderItemId,
      status: item.status,
      actual_allowed_unit_id: item.actualAllowedUnitId || null,
      actual_quantity:
        item.status === "no_disponible" ? 0 : item.actualQuantity,
      notes: item.notes,
    })),
    p_internal_notes: parsed.data.internalNotes,
    p_mark_prepared: parsed.data.markPrepared,
  });

  if (error) {
    return {
      ...orderMutationErrorState(
        error,
        "No se pudo guardar la preparación QB.",
      ),
      orderId: parsed.data.orderId,
    };
  }

  revalidatePath("/pedidos");
  return {
    ...actionState(
      true,
      parsed.data.markPrepared
        ? "Pedido QB preparado."
        : "Preparacion QB guardada.",
    ),
    orderId: parsed.data.orderId,
  };
}

export async function confirmQbOrderDeliveryAction(
  _previous: QbOrderActionState,
  formData: FormData,
): Promise<QbOrderActionState> {
  await requireRoleAccess("/pedidos");

  const orderId = uuidSchema.safeParse(formData.get("order_id"));
  if (!orderId.success) return actionState(false, "Pedido QB invalido.");

  const { supabase, state } = await getSupabaseOrState();
  if (!supabase) return state;

  const { error } = await supabase.rpc("confirm_qb_order_delivery_versioned", {
    p_order_id: orderId.data,
    p_expected_updated_at: formData.get("expected_updated_at"),
  });

  if (error) {
    return orderMutationErrorState(
      error,
      "No se pudo confirmar la entrega QB.",
    );
  }

  revalidatePath("/pedidos");
  return actionState(true, "Entrega QB confirmada y stock descontado.");
}

export async function cancelQbOrderBeforeDeliveryAction(
  _previous: QbOrderActionState,
  formData: FormData,
): Promise<QbOrderActionState> {
  await requireRoleAccess("/pedidos");

  const orderId = uuidSchema.safeParse(formData.get("order_id"));
  const reason = z
    .string()
    .max(500)
    .optional()
    .safeParse(formData.get("reason") ?? "");

  if (!orderId.success || !reason.success) {
    return actionState(false, "Datos de cancelacion invalidos.");
  }

  const { supabase, state } = await getSupabaseOrState();
  if (!supabase) return state;

  const { error } = await supabase.rpc(
    "cancel_qb_order_before_delivery_versioned",
    {
      p_order_id: orderId.data,
      p_expected_updated_at: formData.get("expected_updated_at"),
      p_reason: reason.data,
    },
  );

  if (error) {
    return orderMutationErrorState(error, "No se pudo cancelar el pedido QB.");
  }

  revalidatePath("/pedidos");
  return actionState(true, "Pedido QB cancelado antes de entrega.");
}

export async function resolveQbCommercialOrderUnitAction(productId: string,label: string) {
  const auth=await requireRoleAccess("/pedidos");
  if(auth.user.role!=="administrador" && auth.user.role!=="supervisor") return {error:"No tienes permiso para crear pedidos."};
  if(!z.uuid().safeParse(productId).success || !label.trim() || label.trim().length>120) return {error:"Escribe una unidad comercial válida."};
  const supabase=await createSupabaseServerClient();
  if(!supabase) return {error:"No se pudo conectar. Conservamos tu pedido."};
  const {data,error}=await supabase.rpc("ensure_qb_order_commercial_unit",{p_product_id:productId,p_label:label});
  if(error) return {error:error.message};
  return {id:String(data),label:label.trim().toLocaleUpperCase("es")};
}
