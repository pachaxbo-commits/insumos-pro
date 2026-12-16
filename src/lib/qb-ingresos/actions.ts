"use server";

import { hasPurchaseCostPrecision, measuredPurchaseReference, purchaseTotal, referenceCostForUnit, roundPurchaseFactor } from "@/lib/warehouse-purchases/model";

import { revalidatePath } from "next/cache";
import { z } from "zod";

import { writeAuditLog } from "@/lib/audit/log";
import { requireAuthenticatedUser } from "@/lib/auth/session";
import { createSupabaseServerClient } from "@/lib/supabase/server";

type ActionState = {
  success: boolean;
  message?: string;
};

type QbUnitRow = {
  id: string;
  dimension_id: string;
  code: string;
  name: string;
  symbol: string;
  conversion_factor_to_base: number;
  is_base: boolean;
  is_active: boolean;
};

type QbProductPresentationRow = {
  id: string;
  product_id: string;
  name: string;
  symbol: string;
  contained_quantity: number;
  contained_unit_id: string;
  base_quantity: number;
  base_unit_id: string;
  conversion_factor_to_base: number;
  allow_purchase: boolean;
  is_active: boolean;
};

type QbProductAllowedUnitRow = {
  id: string;
  product_id: string;
  usage_context: string;
  unit_id: string | null;
  presentation_id: string | null;
  quantity_step: number | null;
  min_quantity: number | null;
  is_active: boolean;
};

type QbProductUnitSettingsRow = {
  product_id: string;
  base_unit_id: string;
  inventory_unit_id: string | null;
  base_inventory_unit_id: string | null;
  is_classifiable: boolean;
  classification_mode: string;
  is_qb_active: boolean;
};

const mutationRoles = new Set(["administrador", "inventario", "supervisor"]);
const initialState: ActionState = { success: false };

const optionalText = z.preprocess(
  (value) => {
    if (typeof value !== "string") return null;
    const trimmed = value.trim();
    return trimmed.length ? trimmed : null;
  },
  z.string().nullable(),
);

const optionalNonNegativeNumber = z.preprocess(
  (value) => {
    if (typeof value !== "string" && typeof value !== "number") return null;
    if (typeof value === "string" && !value.trim()) return null;
    return value;
  },
  z.coerce.number().finite().min(0).nullable(),
);

const booleanField = z.union([
  z.boolean(),
  z.enum(["true", "false"]).transform((value) => value === "true"),
]);

const optionalUuid = z.preprocess((value) => value === "" || value == null ? null : value, z.uuid().nullable());

const createReceiptSchema = z.object({
  receipt_date: z.string().min(10, "Selecciona una fecha."),
  reference_code: optionalText,
  supplier_name: optionalText,
  product_id: z.uuid("Selecciona un producto."),
  allowed_unit_id: optionalUuid,
  purchase_unit_id: optionalUuid,
  commercial_label: optionalText,
  source_quantity: z.coerce
    .number()
    .finite("La cantidad recibida debe ser valida.")
    .positive("La cantidad recibida debe ser mayor a cero."),
  unit_cost: optionalNonNegativeNumber,
  requires_classification: booleanField,
  notes: optionalText,
  reference_unit_id: z.preprocess((value) => value === "" || value == null ? null : value, z.uuid().nullable()),
  reference_price: optionalNonNegativeNumber,
  reference_price_origin: z.preprocess((value) => value === "" || value == null ? null : value, z.enum(["manual", "calculated"]).nullable()),
  effective_quantity: z.preprocess(value => value === "" || value == null ? null : value, z.coerce.number().finite().positive().max(999999999).nullable()),
  effective_unit_id: optionalUuid,
  observed_weight_value: z.preprocess(value => value === "" || value == null ? null : value, z.coerce.number().finite().positive().max(999999999).nullable()),
  observed_weight_unit_id: optionalUuid,
  warehouse_purchase: z.preprocess((value) => value === "true" || value === true, z.boolean()),
}).superRefine((value, context) => {
  const selectedCount = Number(Boolean(value.allowed_unit_id)) + Number(Boolean(value.purchase_unit_id)) + Number(Boolean(value.commercial_label));
  if (selectedCount !== 1) {
    context.addIssue({ code: "custom", message: "Selecciona una unidad física, una presentación configurada o escribe la presentación comercial sin equivalencia." });
  }
});

const lineIdSchema = z.object({
  line_id: z.uuid("Linea invalida."),
});

const confirmReceiptSchema = z.object({
  id: z.uuid("Ingreso invalido."),
  confirmation: z.literal("CONFIRMAR", {
    error: "Escribe CONFIRMAR para confirmar el ingreso.",
  }),
});

const annulReceiptSchema = z.object({
  id: z.uuid("Ingreso invalido."),
  reason: z.string().trim().min(4, "El motivo debe tener al menos 4 caracteres."),
});

const resultPercentageSchema = z.coerce
  .number()
  .finite("El porcentaje debe ser válido.")
  .min(0, "El porcentaje no puede ser negativo.")
  .max(100, "El porcentaje no puede superar 100%.");

async function assertCanManageQbIngresos() {
  const auth = await requireAuthenticatedUser();

  if (!auth.user.role || !mutationRoles.has(auth.user.role)) {
    return {
      allowed: false as const,
      message: "Tu rol solo permite lectura en ingresos QB.",
    };
  }

  const supabase = await createSupabaseServerClient();

  if (!supabase) {
    return {
      allowed: false as const,
      message: "Supabase no esta configurado.",
    };
  }

  return { allowed: true as const, supabase, userId: auth.user.id, role: auth.user.role };
}

function revalidateQbIngresos() {
  revalidatePath("/ingresos");
  revalidatePath("/ingresos/compras-almacen");
  revalidatePath("/productos");
  revalidatePath("/inventario");
}

function isStepAligned(quantity: number, step: number | null) {
  if (!step) return true;
  const ratio = quantity / step;
  return Math.abs(ratio - Math.round(ratio)) < 0.000001;
}

function roundQuantity(value: number) {
  return Math.round(value * 1_000_000) / 1_000_000;
}

function roundMoney(value: number) {
  return Math.round(value * 10_000) / 10_000;
}

function normalizeBusinessMessage(message?: string) {
  if (!message) return "No se pudo completar la operacion.";

  const classificationMessages: Array<[string, string]> = [
    ["QB_CLASSIFICATION_AUTH_REQUIRED", "Inicia sesion nuevamente para guardar la clasificacion."],
    ["QB_CLASSIFICATION_ROLE_REQUIRED", "Tu usuario no puede registrar clasificaciones."],
    ["QB_CLASSIFICATION_LINE_NOT_FOUND", "No se encontro la linea de ingreso."],
    ["QB_CLASSIFICATION_DRAFT_REQUIRED", "Solo se puede clasificar un ingreso en borrador."],
    ["QB_CLASSIFICATION_NOT_REQUIRED", "Esta linea no requiere clasificacion."],
    ["QB_CLASSIFICATION_RESULTS_REQUIRED", "Agrega los productos resultado de la clasificacion."],
    ["QB_CLASSIFICATION_INVALID_PERCENTAGE", "Revisa los porcentajes ingresados."],
    ["QB_CLASSIFICATION_DUPLICATE_OUTPUT", "Un producto resultado esta repetido."],
    ["QB_CLASSIFICATION_OUTPUT_INVALID", "La configuracion contiene un resultado no permitido."],
    ["QB_CLASSIFICATION_PRODUCT_INACTIVE", "Uno de los productos resultado no esta activo."],
    ["QB_CLASSIFICATION_PERCENTAGE_TOTAL", "Los porcentajes deben sumar exactamente 100%."],
    ["QB_CLASSIFICATION_POSITIVE_RESULT_REQUIRED", "Al menos un resultado debe tener porcentaje positivo."],
    ["QB_CLASSIFICATION_NON_POSITIVE_QUANTITY", "Un porcentaje positivo produjo una cantidad no valida."],
    ["QB_CLASSIFICATION_CONSERVATION_FAILED", "No se pudo conservar exactamente la cantidad recibida."],
  ];

  const classificationMessage = classificationMessages.find(([code]) => message.includes(code));
  if (classificationMessage) return classificationMessage[1];

  if (message.includes("clasificacion debe sumar")) {
    return "La clasificacion debe sumar exactamente la cantidad base recibida.";
  }

  if (message.includes("ya tiene movimientos")) {
    return "Este ingreso ya fue confirmado o tiene movimientos asociados.";
  }

  if (message.includes("Solo se pueden confirmar")) {
    return "Solo se pueden confirmar ingresos en borrador.";
  }

  return message;
}

async function loadReceiptLine(
  supabase: NonNullable<Awaited<ReturnType<typeof createSupabaseServerClient>>>,
  lineId: string,
) {
  const { data, error } = await supabase
    .from("qb_merchandise_receipt_lines")
    .select(
      "id, receipt_id, product_id, base_quantity, total_cost, requires_classification, receipt:qb_merchandise_receipts(id, status)",
    )
    .eq("id", lineId)
    .maybeSingle<{
      id: string;
      receipt_id: string;
      product_id: string;
      base_quantity: number;
      total_cost: number;
      requires_classification: boolean;
      receipt: { id: string; status: string } | { id: string; status: string }[] | null;
    }>();

  if (error) return { ok: false as const, message: error.message };
  if (!data) return { ok: false as const, message: "Linea de ingreso no encontrada." };

  const receipt = Array.isArray(data.receipt) ? data.receipt[0] ?? null : data.receipt;

  if (!receipt || receipt.status !== "borrador") {
    return { ok: false as const, message: "Solo se puede clasificar un ingreso en borrador." };
  }

  if (!data.requires_classification) {
    return { ok: false as const, message: "Esta linea no requiere clasificacion." };
  }

  return { ok: true as const, data };
}

export async function createQbMerchandiseReceiptAction(
  _previousState: ActionState = initialState,
  formData: FormData,
): Promise<ActionState> {
  void _previousState;
  const access = await assertCanManageQbIngresos();

  if (!access.allowed) return { success: false, message: access.message };

  const parsed = createReceiptSchema.safeParse(Object.fromEntries(formData));

  if (!parsed.success) {
    return {
      success: false,
      message: parsed.error.issues[0]?.message ?? "Revisa el ingreso de mercaderia.",
    };
  }

  const input = parsed.data;
  if (input.warehouse_purchase && input.unit_cost !== null && !hasPurchaseCostPrecision(input.unit_cost)) {
    return { success: false, message: "El costo de compra admite hasta 4 decimales." };
  }
  if (access.role === "supervisor" && !input.warehouse_purchase) {
    return { success: false, message: "Supervisor solo puede registrar ingresos desde la Hoja de Compras para Almacén." };
  }
  if (input.reference_price !== null && input.reference_unit_id === null) {
    return { success: false, message: "Selecciona la unidad del precio referencial." };
  }
  if (input.reference_price_origin === "manual" && input.reference_price === null) {
    return { success: false, message: "Escribe el precio referencial manual." };
  }
  if ((input.effective_quantity === null) !== (input.effective_unit_id === null)) {
    return { success: false, message: "Completa cantidad y unidad física recibida." };
  }
  if ((input.observed_weight_value === null) !== (input.observed_weight_unit_id === null) ||
      (input.observed_weight_value !== null && input.effective_quantity === null)) {
    return { success: false, message: "Para documentar peso, completa también la cantidad de inventario recibida y ambas unidades." };
  }
  if (!input.warehouse_purchase && input.effective_quantity !== null) {
    return { success: false, message: "La medición directa se registra desde la Hoja de Compras." };
  }
  const [productResult, settingsResult, allowedUnitResult] = await Promise.all([
    access.supabase
      .from("qb_operational_products")
      .select("id, name, is_active, requires_classification")
      .eq("id", input.product_id)
      .maybeSingle<{ id: string; name: string; is_active: boolean; requires_classification: boolean }>(),
    access.supabase
      .from("qb_operational_product_unit_settings")
      .select(
        "product_id, base_unit_id, inventory_unit_id, base_inventory_unit_id, is_classifiable, classification_mode, is_qb_active",
      )
      .eq("product_id", input.product_id)
      .maybeSingle<QbProductUnitSettingsRow>(),
    input.allowed_unit_id ? access.supabase
      .from("qb_product_allowed_units")
      .select(
        "id, product_id, usage_context, unit_id, presentation_id, quantity_step, min_quantity, is_active",
      )
      .eq("id", input.allowed_unit_id)
      .maybeSingle<QbProductAllowedUnitRow>() : Promise.resolve({ data: null, error: null }),
  ]);

  const firstError = productResult.error ?? settingsResult.error ?? allowedUnitResult.error;
  if (firstError) return { success: false, message: firstError.message };

  if (!productResult.data?.is_active) {
    return { success: false, message: "El producto recibido no existe o esta inactivo." };
  }

  const settings = settingsResult.data;
  if (!settings?.is_qb_active) {
    return { success: false, message: "Configura y activa este producto para QB antes de recibir." };
  }

  const requiresClassification = Boolean(
    productResult.data.requires_classification || settings.is_classifiable,
  );

  if (requiresClassification && (!settings.is_classifiable || settings.classification_mode !== "percentage")) {
    return {
      success: false,
      message: "Este producto requiere una configuracion de clasificacion porcentual valida.",
    };
  }

  if (requiresClassification) {
    const { count, error: outputsError } = await access.supabase
      .from("qb_product_classification_outputs")
      .select("id", { count: "exact", head: true })
      .eq("source_product_id", input.product_id)
      .eq("output_type", "product")
      .eq("is_active", true);

    if (outputsError) return { success: false, message: outputsError.message };
    if (!count) {
      return {
        success: false,
        message: "Este producto requiere clasificación, pero todavía no tiene productos resultantes configurados.",
      };
    }
  }

  const baseUnitId =
    settings.base_inventory_unit_id ?? settings.inventory_unit_id ?? settings.base_unit_id;

  const baseUnitResult = await access.supabase
    .from("qb_units")
    .select("id, dimension_id, code, name, symbol, conversion_factor_to_base, is_base, is_active")
    .eq("id", baseUnitId)
    .maybeSingle<QbUnitRow>();

  if (baseUnitResult.error) return { success: false, message: baseUnitResult.error.message };
  if (!baseUnitResult.data?.is_active) {
    return { success: false, message: "La unidad base de inventario del producto no esta activa." };
  }

  const baseUnit = baseUnitResult.data;
  const dimensionResult = await access.supabase
    .from("qb_unit_dimensions")
    .select("code")
    .eq("id", baseUnit.dimension_id)
    .maybeSingle<{ code: string }>();
  if (dimensionResult.error) return { success: false, message: dimensionResult.error.message };
  const dimensionCode = dimensionResult.data?.code ?? "desconocida";
  const isCurrencyUnit = (unit: Pick<QbUnitRow, "symbol">) =>
    ["BS", "BOB"].includes(unit.symbol.trim().toUpperCase().replaceAll(".", ""));
  if (isCurrencyUnit(baseUnit)) {
    return {
      success: false,
      message: "Este producto tiene una unidad monetaria como base de inventario. Corrige su unidad física antes de registrar compras.",
    };
  }

  let allowedUnit = allowedUnitResult.data;
  let selectedPurchaseUnit: QbUnitRow | null = null;
  const isUnmeasuredCommercial = Boolean(input.commercial_label);
  if (isUnmeasuredCommercial && (!input.warehouse_purchase || input.allowed_unit_id || input.purchase_unit_id)) {
    return { success: false, message: "La presentación sin equivalencia solo puede registrarse como compra de almacén." };
  }
  if (input.purchase_unit_id) {
    const [purchaseUnitResult, existingMappingResult] = await Promise.all([
      access.supabase
        .from("qb_units")
        .select("id, dimension_id, code, name, symbol, conversion_factor_to_base, is_base, is_active")
        .eq("id", input.purchase_unit_id)
        .maybeSingle<QbUnitRow>(),
      access.supabase
        .from("qb_product_allowed_units")
        .select("id, product_id, usage_context, unit_id, presentation_id, quantity_step, min_quantity, is_active")
        .eq("product_id", input.product_id)
        .eq("usage_context", "recepcion")
        .eq("unit_id", input.purchase_unit_id)
        .maybeSingle<QbProductAllowedUnitRow>(),
    ]);
    if (purchaseUnitResult.error || existingMappingResult.error) {
      return { success: false, message: "No se pudo validar la unidad física seleccionada." };
    }
    const purchaseUnit = purchaseUnitResult.data;
    if (!purchaseUnit?.is_active || isCurrencyUnit(purchaseUnit) || purchaseUnit.dimension_id !== baseUnit.dimension_id ||
      (dimensionCode === "legacy_dump" && purchaseUnit.id !== baseUnit.id) ||
      (dimensionCode === "unidad" && purchaseUnit.id !== baseUnit.id && Number(purchaseUnit.conversion_factor_to_base) === 1 && Number(baseUnit.conversion_factor_to_base) === 1)) {
      return { success: false, message: "La unidad seleccionada no es física o no es compatible con la unidad base del producto." };
    }
    const existingMapping = existingMappingResult.data;
    if (existingMapping && !existingMapping.is_active) {
      return { success: false, message: "Esta unidad está deshabilitada para recepción de este producto. Pide al administrador que revise su configuración." };
    }
    selectedPurchaseUnit = purchaseUnit;
    allowedUnit = existingMapping;
  }
  if (!isUnmeasuredCommercial && !input.purchase_unit_id && (
    !allowedUnit?.is_active ||
    allowedUnit.product_id !== input.product_id ||
    allowedUnit.usage_context !== "recepcion"
  )) {
    return { success: false, message: "La unidad seleccionada no esta permitida para recepcion de este producto." };
  }
  if (allowedUnit?.min_quantity && input.source_quantity < allowedUnit.min_quantity) {
    return { success: false, message: `La cantidad minima para esta recepcion es ${allowedUnit.min_quantity}.` };
  }
  if (!isStepAligned(input.source_quantity, allowedUnit?.quantity_step ?? null)) {
    return { success: false, message: `La cantidad debe respetar el incremento ${allowedUnit?.quantity_step}.` };
  }
  let referenceUnit: QbUnitRow | null = null;
  if (input.reference_unit_id) {
    const { data: referenceUnitData, error: referenceError } = await access.supabase
      .from("qb_units")
      .select("id, dimension_id, code, name, symbol, conversion_factor_to_base, is_base, is_active")
      .eq("id", input.reference_unit_id)
      .maybeSingle<QbUnitRow>();
    if (referenceError) return { success: false, message: referenceError.message };
    if (!referenceUnitData?.is_active || referenceUnitData.dimension_id !== baseUnit.dimension_id ||
      Number(referenceUnitData.conversion_factor_to_base) <= 0 || dimensionCode === "legacy_dump") {
      return { success: false, message: "Elige una unidad física activa compatible con el producto." };
    }
    referenceUnit = referenceUnitData;
  }
  let sourceKind: "universal_unit" | "product_presentation" | "commercial_unmeasured";
  let sourceLabel: string;
  let sourceUnitId: string | null = null;
  let referenceSourceFactor: number | null = null;
  let presentationId: string | null = null;
  let conversionFactorToBase: number;
  let snapshotPayload: Record<string, unknown>;

  if (isUnmeasuredCommercial) {
    sourceKind = "commercial_unmeasured";
    sourceLabel = input.commercial_label!;
    conversionFactorToBase = 0;
    snapshotPayload = {
      commercial_label: input.commercial_label,
      measurement_required_before_stock: true,
      base_unit: baseUnit,
    };
  } else if (input.purchase_unit_id && selectedPurchaseUnit) {
    sourceKind = "universal_unit";
    sourceUnitId = selectedPurchaseUnit.id;
    referenceSourceFactor = Number(selectedPurchaseUnit.conversion_factor_to_base);
    sourceLabel = `${selectedPurchaseUnit.name} (${selectedPurchaseUnit.symbol})`;
    conversionFactorToBase =
      Number(selectedPurchaseUnit.conversion_factor_to_base) / Number(baseUnit.conversion_factor_to_base);
    snapshotPayload = {
      source_unit: selectedPurchaseUnit,
      base_unit: baseUnit,
      selected_from_warehouse_purchase: true,
    };
  } else if (allowedUnit?.unit_id) {
    const unitResult = await access.supabase
      .from("qb_units")
      .select("id, dimension_id, code, name, symbol, conversion_factor_to_base, is_base, is_active")
      .eq("id", allowedUnit.unit_id)
      .maybeSingle<QbUnitRow>();

    if (unitResult.error) return { success: false, message: unitResult.error.message };
    if (!unitResult.data?.is_active) {
      return { success: false, message: "La unidad de recepcion no esta activa." };
    }

    const sourceUnit = unitResult.data;

    if (sourceUnit.dimension_id !== baseUnit.dimension_id) {
      return {
        success: false,
        message: "La unidad de recepcion y la unidad base del producto pertenecen a dimensiones distintas.",
      };
    }
    if (dimensionCode === "legacy_dump" && sourceUnit.id !== baseUnit.id) {
      return { success: false, message: "Este producto usa unidades heredadas sin equivalencias seguras. Elige su unidad base o registra la presentación comercial sin equivalencia." };
    }
    if (dimensionCode === "unidad" && sourceUnit.id !== baseUnit.id && Number(sourceUnit.conversion_factor_to_base) === 1 && Number(baseUnit.conversion_factor_to_base) === 1) {
      return { success: false, message: "Las presentaciones por envase o contenedor sin equivalencia fija deben registrarse como presentación configurada o compra comercial sin equivalencia." };
    }

    sourceKind = "universal_unit";
    sourceUnitId = sourceUnit.id;
    referenceSourceFactor = Number(sourceUnit.conversion_factor_to_base);
    sourceLabel = `${sourceUnit.name} (${sourceUnit.symbol})`;
    conversionFactorToBase =
      Number(sourceUnit.conversion_factor_to_base) / Number(baseUnit.conversion_factor_to_base);
    snapshotPayload = {
      source_unit: sourceUnit,
      base_unit: baseUnit,
      allowed_unit_id: allowedUnit.id,
    };
  } else if (allowedUnit?.presentation_id) {
    const presentationResult = await access.supabase
      .from("qb_product_presentations")
      .select(
        "id, product_id, name, symbol, contained_quantity, contained_unit_id, base_quantity, base_unit_id, conversion_factor_to_base, allow_purchase, is_active",
      )
      .eq("id", allowedUnit.presentation_id)
      .maybeSingle<QbProductPresentationRow>();

    if (presentationResult.error) {
      return { success: false, message: presentationResult.error.message };
    }
    if (
      !presentationResult.data?.is_active ||
      !presentationResult.data.allow_purchase ||
      presentationResult.data.product_id !== input.product_id
    ) {
      return { success: false, message: "La presentacion de recepcion no esta activa para este producto." };
    }

    const presentation = presentationResult.data;
    const presentationBaseUnitResult = await access.supabase
      .from("qb_units")
      .select("id, dimension_id, code, name, symbol, conversion_factor_to_base, is_base, is_active")
      .eq("id", presentation.base_unit_id)
      .maybeSingle<QbUnitRow>();

    if (presentationBaseUnitResult.error) {
      return { success: false, message: presentationBaseUnitResult.error.message };
    }
    if (!presentationBaseUnitResult.data?.is_active) {
      return { success: false, message: "La unidad base de la presentacion no esta activa." };
    }

    const presentationBaseUnit = presentationBaseUnitResult.data;

    if (presentationBaseUnit.dimension_id !== baseUnit.dimension_id) {
      return {
        success: false,
        message: "La presentacion y la unidad base del producto pertenecen a dimensiones distintas.",
      };
    }
    if (dimensionCode === "legacy_dump" && presentationBaseUnit.id !== baseUnit.id) {
      return { success: false, message: "La presentación no tiene una equivalencia segura con la unidad base del producto." };
    }

    referenceSourceFactor = Number(presentation.conversion_factor_to_base) * Number(presentationBaseUnit.conversion_factor_to_base);
    sourceKind = "product_presentation";
    presentationId = presentation.id;
    sourceLabel = `${presentation.name} (${presentation.symbol})`;
    conversionFactorToBase =
      Number(presentation.conversion_factor_to_base) *
      (Number(presentationBaseUnit.conversion_factor_to_base) /
        Number(baseUnit.conversion_factor_to_base));
    snapshotPayload = {
      presentation,
      presentation_base_unit: presentationBaseUnit,
      base_unit: baseUnit,
      allowed_unit_id: allowedUnit?.id ?? null,
    };
  } else {
    return { success: false, message: "La unidad permitida no tiene unidad ni presentacion." };
  }

  conversionFactorToBase = roundPurchaseFactor(conversionFactorToBase);
  const baseQuantity = roundQuantity(input.source_quantity * conversionFactorToBase);
  const totalCost = input.warehouse_purchase
    ? purchaseTotal(input.source_quantity, input.unit_cost ?? 0)
    : roundMoney((input.unit_cost ?? 0) * input.source_quantity);
  let referencePriceToSave = input.reference_price;
  let referenceOriginToSave = input.reference_price === null ? null : "manual";
  if (input.effective_quantity !== null) {
    const { data: measuredUnit, error: measuredError } = await access.supabase.from("qb_units")
      .select("id,dimension_id,conversion_factor_to_base,is_active").eq("id",input.effective_unit_id!).maybeSingle();
    if (measuredError || !measuredUnit?.is_active || measuredUnit.dimension_id !== baseUnit.dimension_id || Number(measuredUnit.conversion_factor_to_base) <= 0 || dimensionCode === "legacy_dump") {
      return { success: false, message: "La medición debe usar una unidad física activa y compatible con el inventario." };
    }
    if (input.reference_price_origin === "calculated") {
      if (!referenceUnit || input.unit_cost === null) return { success: false, message: "Falta costo o unidad referencial." };
      referencePriceToSave = measuredPurchaseReference(String(input.unit_cost),String(input.source_quantity),String(input.effective_quantity),
        {dimensionId:measuredUnit.dimension_id,factorToBase:Number(measuredUnit.conversion_factor_to_base)},
        {dimensionId:referenceUnit.dimension_id,factorToBase:Number(referenceUnit.conversion_factor_to_base)},
        {dimensionId:baseUnit.dimension_id,factorToBase:Number(baseUnit.conversion_factor_to_base)});
      referenceOriginToSave = "calculated";
    }
  } else if (input.reference_price_origin === "calculated") {
    const target = referenceUnit as QbUnitRow | null;
    if (!target || sourceKind === "commercial_unmeasured" || conversionFactorToBase <= 0 ||
      dimensionCode === "legacy_dump" || input.unit_cost === null || referenceSourceFactor === null) {
      return { success: false, message: "No existe equivalencia segura para calcular esta referencia." };
    }
    referencePriceToSave = referenceCostForUnit(input.unit_cost,
      { dimensionId: baseUnit.dimension_id, factorToBase: referenceSourceFactor },
      { dimensionId: target.dimension_id, factorToBase: Number(target.conversion_factor_to_base) });
    referenceOriginToSave = "calculated";
  }

  if (input.purchase_unit_id && !allowedUnit) {
    const { data: allowedUnitId, error: allowedUnitError } = await access.supabase.rpc(
      "ensure_qb_reception_unit_for_purchase",
      { p_product_id: input.product_id, p_unit_id: input.purchase_unit_id },
    );
    if (allowedUnitError || typeof allowedUnitId !== "string") {
      return {
        success: false,
        message: allowedUnitError?.message ?? "No se pudo habilitar esta unidad para recepción.",
      };
    }
    const { data: createdMapping, error: mappingReadError } = await access.supabase
      .from("qb_product_allowed_units")
      .select("id, product_id, usage_context, unit_id, presentation_id, quantity_step, min_quantity, is_active")
      .eq("id", allowedUnitId)
      .maybeSingle<QbProductAllowedUnitRow>();
    if (mappingReadError || !createdMapping?.is_active) {
      return { success: false, message: "No se pudo recuperar la unidad habilitada para recepción." };
    }
    allowedUnit = createdMapping;
  }
  if (input.purchase_unit_id && allowedUnit) {
    snapshotPayload = { ...snapshotPayload, allowed_unit_id: allowedUnit.id };
  }

  if (input.warehouse_purchase) {
    const purchase = {
      p_receipt_date: input.receipt_date,
      p_product_id: input.product_id,
      p_allowed_unit_id: allowedUnit?.id ?? null,
      p_source_kind: sourceKind,
      p_source_unit_id: sourceUnitId,
      p_product_presentation_id: presentationId,
      p_source_label: sourceLabel,
      p_source_quantity: input.source_quantity,
      p_base_unit_id: baseUnit.id,
      p_base_unit_symbol: baseUnit.symbol,
      p_base_quantity: baseQuantity,
      p_conversion_factor: conversionFactorToBase,
      p_unit_cost: input.unit_cost ?? 0,
      p_total_cost: totalCost,
      p_reference_unit_id: input.reference_price === null ? null : input.reference_unit_id,
      p_reference_price: referencePriceToSave,
      p_reference_price_origin: referenceOriginToSave,
      p_notes: input.notes,
      p_dimension_code: dimensionCode,
      p_snapshot: snapshotPayload,
    };
    const { error } = input.effective_quantity !== null
      ? await access.supabase.rpc("create_qb_measured_warehouse_purchase_draft", {
          p_purchase: { ...purchase, p_observed_weight_value: input.observed_weight_value, p_observed_weight_unit_id: input.observed_weight_unit_id }, p_effective_quantity: input.effective_quantity, p_effective_unit_id: input.effective_unit_id,
        })
      : await access.supabase.rpc("create_qb_warehouse_purchase_draft", purchase);

    if (error) return { success: false, message: error.message };
    revalidateQbIngresos();
    return { success: true, message: "Compra guardada como borrador. El total comercial quedó registrado; ahora puedes ingresar la cantidad física realmente recibida en Cargar stock. El stock cambiará al confirmar el ingreso." };
  }

  const { data: receipt, error: receiptError } = await access.supabase
    .from("qb_merchandise_receipts")
    .insert({
      receipt_date: input.receipt_date,
      reference_code: input.reference_code,
      supplier_name: input.supplier_name,
      notes: input.notes,
      created_by: access.userId,
      updated_by: access.userId,
    })
    .select("id")
    .single<{ id: string }>();

  if (receiptError || !receipt) {
    return { success: false, message: receiptError?.message ?? "No se pudo crear el ingreso." };
  }

  const { data: line, error: lineError } = await access.supabase
    .from("qb_merchandise_receipt_lines")
    .insert({
      receipt_id: receipt.id,
      product_id: input.product_id,
      allowed_unit_id: allowedUnit?.id ?? null,
      source_kind: sourceKind,
      source_unit_id: sourceUnitId,
      product_presentation_id: presentationId,
      source_label: sourceLabel,
      source_quantity: input.source_quantity,
      base_unit_id: baseUnit.id,
      base_unit_symbol: baseUnit.symbol,
      base_quantity: baseQuantity,
      conversion_factor_to_base: conversionFactorToBase,
      unit_cost: input.unit_cost,
      total_cost: totalCost,
      is_warehouse_purchase: input.warehouse_purchase,
      reference_unit_id: input.reference_unit_id,
      reference_price: referencePriceToSave,
      reference_price_origin: referenceOriginToSave,
      requires_classification: requiresClassification,
      notes: input.notes,
      created_by: access.userId,
      updated_by: access.userId,
    })
    .select("id")
    .single<{ id: string }>();

  if (lineError || !line) {
    return { success: false, message: lineError?.message ?? "No se pudo crear la linea del ingreso." };
  }

  const { data: snapshot, error: snapshotError } = await access.supabase
    .from("qb_conversion_snapshots")
    .insert({
      source_table: "qb_merchandise_receipt_lines",
      source_id: line.id,
      product_id: input.product_id,
      dimension_code: dimensionCode,
      source_kind: sourceKind,
      source_unit_id: sourceUnitId,
      product_presentation_id: presentationId,
      source_label: sourceLabel,
      source_quantity: input.source_quantity,
      base_unit_id: baseUnit.id,
      base_unit_symbol: baseUnit.symbol,
      base_quantity: baseQuantity,
      conversion_factor_to_base: conversionFactorToBase,
      snapshot: snapshotPayload,
      created_by: access.userId,
    })
    .select("id")
    .single<{ id: string }>();

  if (snapshotError || !snapshot) {
    return { success: false, message: snapshotError?.message ?? "No se pudo guardar el snapshot." };
  }

  const { error: lineSnapshotError } = await access.supabase
    .from("qb_merchandise_receipt_lines")
    .update({ conversion_snapshot_id: snapshot.id, updated_by: access.userId })
    .eq("id", line.id);

  if (lineSnapshotError) return { success: false, message: lineSnapshotError.message };

  await writeAuditLog({
    supabase: access.supabase,
    userId: access.userId,
    action: "create_qb_merchandise_receipt",
    entityType: "qb_merchandise_receipt",
    entityId: receipt.id,
    metadata: {
      product_id: input.product_id,
      source_label: sourceLabel,
      source_quantity: input.source_quantity,
      base_quantity: baseQuantity,
      requires_classification: requiresClassification,
    },
  });

  revalidateQbIngresos();
  return { success: true, message: "Ingreso QB creado como borrador." };
}

export async function saveQbMerchandiseClassificationAction(
  _previousState: ActionState = initialState,
  formData: FormData,
): Promise<ActionState> {
  void _previousState;
  const access = await assertCanManageQbIngresos();

  if (!access.allowed) return { success: false, message: access.message };

  const parsed = lineIdSchema.safeParse(Object.fromEntries(formData));

  if (!parsed.success) {
    return {
      success: false,
      message: parsed.error.issues[0]?.message ?? "Linea de clasificacion invalida.",
    };
  }

  const lineResult = await loadReceiptLine(access.supabase, parsed.data.line_id);
  if (!lineResult.ok) return { success: false, message: lineResult.message };

  const parsedCount = z.coerce.number().int().min(1).max(30).safeParse(formData.get("result_count"));

  if (!parsedCount.success) {
    return { success: false, message: "La clasificacion tiene una cantidad de filas invalida." };
  }

  const rows: Array<{ output_id: string; percentage: number }> = [];

  for (let index = 0; index < parsedCount.data; index += 1) {
    const outputId = formData.get(`output_id_${index}`);
    const percentage = formData.get(`percentage_${index}`);

    if (typeof outputId !== "string" || !outputId.trim()) continue;

    const parsedPercentage = resultPercentageSchema.safeParse(percentage);
    if (!parsedPercentage.success) {
      return {
        success: false,
        message: `Fila ${index + 1}: ${parsedPercentage.error.issues[0]?.message ?? "porcentaje inválido."}`,
      };
    }

    rows.push({
      output_id: outputId,
      percentage: parsedPercentage.data,
    });
  }

  if (!rows.length) {
    return { success: false, message: "Agrega al menos un producto resultado." };
  }

  const total = rows.reduce((sum, row) => sum + row.percentage, 0);
  if (Math.abs(total - 100) > 0.000001) {
    return {
      success: false,
      message: "Los porcentajes deben sumar exactamente 100%.",
    };
  }

  const { error } = await access.supabase.rpc("save_qb_merchandise_classification_percentages", {
    p_line_id: lineResult.data.id,
    p_results: rows,
  });

  if (error) return { success: false, message: normalizeBusinessMessage(error.message) };

  revalidateQbIngresos();
  return { success: true, message: "Distribución porcentual guardada." };
}

export async function confirmQbMerchandiseReceiptAction(
  _previousState: ActionState = initialState,
  formData: FormData,
): Promise<ActionState> {
  void _previousState;
  const access = await assertCanManageQbIngresos();

  if (!access.allowed) return { success: false, message: access.message };

  const parsed = confirmReceiptSchema.safeParse(Object.fromEntries(formData));

  if (!parsed.success) {
    return {
      success: false,
      message: parsed.error.issues[0]?.message ?? "Revisa la confirmacion.",
    };
  }

  const { error } = await access.supabase.rpc("confirm_qb_merchandise_receipt", {
    p_receipt_id: parsed.data.id,
  });

  if (error) return { success: false, message: normalizeBusinessMessage(error.message) };

  revalidateQbIngresos();
  return { success: true, message: "Ingreso QB confirmado y stock actualizado." };
}

export async function annulQbMerchandiseReceiptAction(
  _previousState: ActionState = initialState,
  formData: FormData,
): Promise<ActionState> {
  void _previousState;
  const access = await assertCanManageQbIngresos();

  if (!access.allowed) return { success: false, message: access.message };

  const parsed = annulReceiptSchema.safeParse(Object.fromEntries(formData));

  if (!parsed.success) {
    return {
      success: false,
      message: parsed.error.issues[0]?.message ?? "Revisa el motivo de anulacion.",
    };
  }

  const { data: receipt, error: receiptError } = await access.supabase
    .from("qb_merchandise_receipts")
    .select("id, status")
    .eq("id", parsed.data.id)
    .maybeSingle<{ id: string; status: string }>();

  if (receiptError) return { success: false, message: receiptError.message };
  if (!receipt) return { success: false, message: "Ingreso QB no encontrado." };
  if (receipt.status !== "borrador") {
    return {
      success: false,
      message: "Solo se anulan borradores. La reversion de ingresos confirmados queda fuera de QB-4.",
    };
  }

  const { count, error: movementError } = await access.supabase
    .from("qb_merchandise_receipt_movements")
    .select("id", { count: "exact", head: true })
    .eq("receipt_id", receipt.id);

  if (movementError) return { success: false, message: movementError.message };
  if ((count ?? 0) > 0) {
    return { success: false, message: "No se puede anular un ingreso con movimientos." };
  }

  const { error } = await access.supabase
    .from("qb_merchandise_receipts")
    .update({
      status: "anulado",
      annulled_by: access.userId,
      annulled_at: new Date().toISOString(),
      annulled_reason: parsed.data.reason,
      updated_by: access.userId,
    })
    .eq("id", receipt.id);

  if (error) return { success: false, message: error.message };

  await writeAuditLog({
    supabase: access.supabase,
    userId: access.userId,
    action: "annul_qb_merchandise_receipt",
    entityType: "qb_merchandise_receipt",
    entityId: receipt.id,
    metadata: {
      reason: parsed.data.reason,
    },
  });

  revalidateQbIngresos();
  return { success: true, message: "Ingreso QB anulado sin afectar inventario." };
}
