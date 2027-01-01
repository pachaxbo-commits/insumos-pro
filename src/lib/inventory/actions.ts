"use server";

import { revalidatePath } from "next/cache";
import { z } from "zod";

import { requireAuthenticatedUser } from "@/lib/auth/session";
import { writeAuditLog } from "@/lib/audit/log";
import { createSupabaseServerClient } from "@/lib/supabase/server";

type ActionState = {
  success: boolean;
  message?: string;
};

const mutationRoles = new Set(["administrador", "inventario"]);

const movementSchema = z.object({
  product_id: z.uuid("Selecciona un producto."),
  physical_unit_id: z.preprocess(v => v === "" || v === undefined ? null : v, z.uuid().nullable()),
  expected_stock: z.preprocess(v => v === "" || v === undefined ? null : v, z.coerce.number().finite().nullable()),
  unit_cost: z.preprocess(v => v === "" || v === undefined ? null : v, z.coerce.number().finite().min(0).max(999999999).nullable()),
  operation_key: z.preprocess(v => v === "" || v === undefined ? null : v, z.uuid().nullable()),
  movement_type: z.enum(["entrada", "salida", "ajuste", "merma"]),
  quantity: z.coerce
    .number()
    .finite("La cantidad debe ser válida.")
    .nonnegative("La cantidad no puede ser negativa."),
  reason: z.string().trim().min(3, "El motivo obligatorio debe tener al menos 3 caracteres.").max(500, "El motivo no puede superar 500 caracteres."),
  notes: z.preprocess(
    (value) => {
      if (typeof value !== "string") return null;
      const trimmed = value.trim();
      return trimmed.length ? trimmed : null;
    },
    z.string().max(2000, "Las notas no pueden superar 2000 caracteres.").nullable(),
  ),
}).superRefine((value, context) => {
  if (value.movement_type !== "ajuste" && value.quantity === 0) {
    context.addIssue({
      code: "custom",
      path: ["quantity"],
      message: "La cantidad debe ser mayor a cero.",
    });
  }
  if (!value.operation_key) {
    context.addIssue({
      code: "custom",
      path: ["operation_key"],
      message: "Recarga el saldo antes de registrar el movimiento.",
    });
  }
  const scale = 1e6;
  if (Math.abs(value.quantity * scale - Math.round(value.quantity * scale)) > 0.0000001) {
    context.addIssue({
      code: "custom",
      path: ["quantity"],
      message: "La cantidad admite como máximo seis decimales.",
    });
  }
});

async function assertCanRegisterMovement() {
  const auth = await requireAuthenticatedUser();

  if (!auth.user.role || !mutationRoles.has(auth.user.role)) {
    return {
      allowed: false as const,
      message: "Tu rol solo permite lectura en inventario.",
    };
  }

  const supabase = await createSupabaseServerClient();

  if (!supabase) {
    return {
      allowed: false as const,
      message: "Supabase no esta configurado.",
    };
  }

  return { allowed: true as const, supabase, userId: auth.user.id };
}

export async function createInventoryMovementAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanRegisterMovement();

  if (!access.allowed) return { success: false, message: access.message };

  const parsed = movementSchema.safeParse(Object.fromEntries(formData));

  if (!parsed.success) {
    return {
      success: false,
      message: parsed.error.issues[0]?.message ?? "Revisa los datos del movimiento.",
    };
  }

  const { data, error } = await access.supabase.rpc("register_qb_stock_adjustment", {
    p_product: parsed.data.product_id,
    p_physical_unit_id: parsed.data.physical_unit_id,
    p_type: parsed.data.movement_type,
    p_quantity: parsed.data.quantity,
    p_expected_stock: parsed.data.expected_stock,
    p_unit_cost: parsed.data.unit_cost,
    p_reason: parsed.data.reason,
    p_notes: parsed.data.notes,
    p_key: parsed.data.operation_key,
  });

  if (error) {
    return { success: false, message: error.message };
  }

  await writeAuditLog({
    supabase: access.supabase,
    userId: access.userId,
    action: "create_inventory_movement",
    entityType: "inventory_movement",
    entityId: typeof data === "string" ? data : null,
    metadata: {
      product_id: parsed.data.product_id,
      physical_unit_id: parsed.data.physical_unit_id,
      movement_type: parsed.data.movement_type,
      quantity: parsed.data.quantity,
      reason: parsed.data.reason,
    },
  });

  revalidatePath("/inventario");
  revalidatePath("/productos");
  revalidatePath("/stock");
  revalidatePath("/reportes");
  revalidatePath("/historial");
  revalidatePath("/catalogo");

  return { success: true, message: "Movimiento registrado correctamente." };
}
