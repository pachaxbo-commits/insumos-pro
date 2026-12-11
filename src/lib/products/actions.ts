"use server";

import { revalidatePath } from "next/cache";
import { z } from "zod";

import { createSupabaseServerClient } from "@/lib/supabase/server";
import { requireAuthenticatedUser } from "@/lib/auth/session";
import { writeAuditLog } from "@/lib/audit/log";
import {
  QB_ALLOWED_UNIT_CONTEXTS,
  QB_CLASSIFICATION_MODES,
} from "@/types/products";
import {
  evaluateOrderUnitCompatibility,
  isCurrencyUnitSymbol,
  type UnitCompatibilityPresentation,
  type UnitCompatibilityUnit,
} from "@/lib/units/compatibility";

type ActionState = {
  success: boolean;
  message?: string;
  productName?: string;
};

const booleanField = z.union([
  z.boolean(),
  z.enum(["true", "false"]).transform((value) => value === "true"),
]);

const optionalText = z.preprocess((value) => {
  if (typeof value !== "string") return null;
  const trimmed = value.trim();
  return trimmed.length ? trimmed : null;
}, z.string().nullable());

const optionalUuid = z.preprocess((value) => {
  if (typeof value !== "string") return null;
  const trimmed = value.trim();
  return trimmed.length ? trimmed : null;
}, z.uuid().nullable());

const optionalPositiveNumber = z.preprocess((value) => {
  if (typeof value !== "string" && typeof value !== "number") return null;
  if (typeof value === "string" && !value.trim()) return null;
  return value;
}, z.coerce.number().finite().positive().nullable());

const qbCodeSchema = z
  .string()
  .trim()
  .min(1, "El codigo es obligatorio.")
  .regex(/^[a-z0-9_]+$/, "Usa solo minusculas, numeros y guion bajo.");

const productSchema = z.object({
  name: z.string().trim().min(2, "El nombre debe tener al menos 2 caracteres."),
  sku: optionalText,
  matrix_color: z
    .string()
    .trim()
    .regex(/^#[0-9a-fA-F]{6}$/, "Selecciona un color válido."),
  controls_actual_weight: booleanField,
  category_id: z.preprocess(
    (value) =>
      typeof value === "string" && value.trim().length ? value.trim() : null,
    z.string().uuid("Selecciona una categoria valida.").nullable().optional(),
  ),
  base_unit_id: z.uuid("Selecciona la unidad base."),
  inventory_unit_id: z.uuid("Selecciona la unidad de inventario."),
  price_unit_id: z.uuid("Selecciona la unidad de precio."),
  stock_min: z.coerce
    .number()
    .finite("El stock minimo debe ser valido.")
    .min(0, "El stock minimo no puede ser negativo."),
  supplier_name: optionalText,
  image_url: optionalText,
  requires_classification: booleanField,
  is_sellable: booleanField,
  catalog_description: z.preprocess((value) => {
    if (typeof value !== "string") return null;
    const trimmed = value.trim();
    return trimmed.length ? trimmed : null;
  }, z.string().max(1000, "La descripcion publica no puede superar 1000 caracteres.").nullable()),
  catalog_sort_order: z.coerce
    .number()
    .int("El orden publico debe ser un entero.")
    .min(0, "El orden publico no puede ser negativo."),
  catalog_min_quantity: z.coerce
    .number()
    .finite("La cantidad minima debe ser valida.")
    .positive("La cantidad minima debe ser mayor a cero."),
  catalog_quantity_step: z.coerce
    .number()
    .finite("El incremento debe ser valido.")
    .positive("El incremento debe ser mayor a cero."),
  is_active: booleanField,
});

const PRODUCT_IMAGE_BUCKET = "product-images";
const MAX_PRODUCT_IMAGE_BYTES = 5 * 1024 * 1024;
const PRODUCT_UNIT_MOVEMENTS_MESSAGE =
  "No puedes cambiar la unidad base porque este producto ya tiene movimientos de inventario.";

function productMutationError(message: string) {
  if (message.includes(PRODUCT_UNIT_MOVEMENTS_MESSAGE)) {
    return PRODUCT_UNIT_MOVEMENTS_MESSAGE;
  }
  if (message.includes("QB_WEIGHT_PRICE_REQUIRES_CONTROL")) {
    return "Activa el control de peso real antes de usar una unidad de precio por peso en un producto controlado por unidades.";
  }
  if (message.includes("QB_CURRENCY_IS_NOT_QUANTITY_UNIT")) {
    return "BS representa dinero, no una cantidad física. Elige KG, LIBRA, CUARTILLA, UNIDAD u otra unidad real.";
  }
  if (message.includes("No puedes desactivar el control de peso real")) {
    return "No puedes desactivar el control de peso real mientras existan pedidos abiertos con medición de peso diferido.";
  }

  return "No se pudo guardar el producto. Revisa los datos e inténtalo nuevamente.";
}

function isCurrencyQuantitySymbol(symbol: string) {
  return isCurrencyUnitSymbol(symbol);
}

async function validateAllowedUnitCompatibility(
  supabase: NonNullable<Awaited<ReturnType<typeof createSupabaseServerClient>>>,
  input: {
    productId: string;
    usageContext: string;
    unitId: string | null;
    presentationId: string | null;
    isActive: boolean;
  },
): Promise<{ ok: true; deferredWeight: boolean } | { ok: false; message: string }> {
  if (!input.isActive || input.usageContext !== "pedido") {
    return { ok: true, deferredWeight: false };
  }

  const [productResult, settingsResult, unitsResult, dimensionsResult, presentationResult] =
    await Promise.all([
      supabase
        .from("products")
        .select("id, controls_actual_weight")
        .eq("id", input.productId)
        .maybeSingle<{ id: string; controls_actual_weight: boolean }>(),
      supabase
        .from("qb_product_unit_settings")
        .select("product_id, base_unit_id, inventory_unit_id, base_inventory_unit_id")
        .eq("product_id", input.productId)
        .maybeSingle<{
          product_id: string;
          base_unit_id: string;
          inventory_unit_id: string | null;
          base_inventory_unit_id: string | null;
        }>(),
      supabase
        .from("qb_units")
        .select("id, dimension_id, code, name, symbol, conversion_factor_to_base, is_base, is_active"),
      supabase.from("qb_unit_dimensions").select("id, code, is_active"),
      input.presentationId
        ? supabase
            .from("qb_product_presentations")
            .select(
              "id, product_id, base_unit_id, name, symbol, base_quantity, conversion_factor_to_base, allow_order, allow_purchase, is_active",
            )
            .eq("id", input.presentationId)
            .maybeSingle<UnitCompatibilityPresentation>()
        : Promise.resolve({ data: null, error: null }),
    ]);

  if (
    productResult.error ||
    settingsResult.error ||
    unitsResult.error ||
    dimensionsResult.error ||
    presentationResult.error
  ) {
    return {
      ok: false,
      message: "No se pudo validar la compatibilidad de la unidad con el inventario del producto.",
    };
  }

  if (!settingsResult.data) {
    return {
      ok: false,
      message: "Guarda primero las unidades base e inventario del producto antes de habilitar unidades de pedido.",
    };
  }

  const allUnits = (unitsResult.data ?? []) as UnitCompatibilityUnit[];
  const dimensionsById = new Map(
    (dimensionsResult.data ?? []).map((dim) => [String(dim.id), String(dim.code)]),
  );
  const baseUnitId =
    settingsResult.data.base_inventory_unit_id ??
    settingsResult.data.inventory_unit_id ??
    settingsResult.data.base_unit_id;
  const baseUnit = allUnits.find((unit) => unit.id === baseUnitId);
  const sourceUnit = input.unitId
    ? allUnits.find((unit) => unit.id === input.unitId)
    : null;

  const compatibility = evaluateOrderUnitCompatibility({
    baseUnit,
    controlsActualWeight: Boolean(productResult.data?.controls_actual_weight),
    sourceUnit,
    presentation: presentationResult.data,
    allUnits,
    dimensionsById,
  });

  if (!compatibility.valid) {
    return {
      ok: false,
      message:
        compatibility.message ??
        "La unidad seleccionada no es compatible con la unidad física de inventario del producto.",
    };
  }

  return { ok: true, deferredWeight: compatibility.physicalMeasurementRequired };
}

async function validatePhysicalProductUnits(
  supabase: NonNullable<Awaited<ReturnType<typeof createSupabaseServerClient>>>,
  unitIds: string[],
) {
  const uniqueIds = [...new Set(unitIds.filter(Boolean))];
  const { data, error } = await supabase
    .from("qb_units")
    .select("id, symbol, is_active")
    .in("id", uniqueIds);

  if (error) return "No se pudieron validar las unidades seleccionadas.";
  if ((data ?? []).length !== uniqueIds.length) {
    return "Selecciona unidades operativas válidas.";
  }

  const invalid = (data ?? []).find(
    (unit) => !unit.is_active || isCurrencyQuantitySymbol(unit.symbol),
  );

  return invalid
    ? "BS representa dinero, no una cantidad física. Elige KG, LIBRA, CUARTILLA, UNIDAD u otra unidad real."
    : null;
}

function detectProductImage(bytes: Uint8Array) {
  if (
    bytes.length >= 3 &&
    bytes[0] === 0xff &&
    bytes[1] === 0xd8 &&
    bytes[2] === 0xff
  ) {
    return { mime: "image/jpeg", extension: "jpg" };
  }
  if (
    bytes.length >= 8 &&
    [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a].every(
      (value, index) => bytes[index] === value,
    )
  ) {
    return { mime: "image/png", extension: "png" };
  }
  if (
    bytes.length >= 12 &&
    String.fromCharCode(...bytes.slice(0, 4)) === "RIFF" &&
    String.fromCharCode(...bytes.slice(8, 12)) === "WEBP"
  ) {
    return { mime: "image/webp", extension: "webp" };
  }
  return null;
}

async function uploadProductImage(
  supabase: NonNullable<Awaited<ReturnType<typeof createSupabaseServerClient>>>,
  productId: string,
  value: FormDataEntryValue | null,
) {
  if (!(value instanceof File) || value.size === 0)
    return { path: null, publicUrl: null };
  if (value.size > MAX_PRODUCT_IMAGE_BYTES)
    throw new Error("La imagen no puede superar 5 MB.");

  const bytes = new Uint8Array(await value.arrayBuffer());
  const detected = detectProductImage(bytes);
  if (!detected || value.type !== detected.mime) {
    throw new Error("Selecciona una imagen JPEG, PNG o WebP válida.");
  }

  const path = `${productId}/${crypto.randomUUID()}.${detected.extension}`;
  const { error } = await supabase.storage
    .from(PRODUCT_IMAGE_BUCKET)
    .upload(path, bytes, {
      contentType: detected.mime,
      cacheControl: "0",
      upsert: true,
    });
  if (error) throw new Error("No se pudo subir la fotografía del producto.");

  return {
    path,
    publicUrl: supabase.storage.from(PRODUCT_IMAGE_BUCKET).getPublicUrl(path)
      .data.publicUrl,
  };
}

function productImagePath(publicUrl: string | null | undefined) {
  if (!publicUrl) return null;
  const marker = `/storage/v1/object/public/${PRODUCT_IMAGE_BUCKET}/`;
  const markerIndex = publicUrl.indexOf(marker);
  if (markerIndex < 0) return null;
  try {
    return decodeURIComponent(publicUrl.slice(markerIndex + marker.length));
  } catch {
    return null;
  }
}

const catalogSchema = z.object({
  name: z.string().trim().min(2, "El nombre debe tener al menos 2 caracteres."),
  description: optionalText,
  catalog_slug: optionalText,
  catalog_sort_order: z.coerce
    .number()
    .int("El orden publico debe ser un entero.")
    .min(0, "El orden publico no puede ser negativo."),
  is_active: booleanField,
});

const unitSchema = z.object({
  name: z.string().trim().min(2, "El nombre debe tener al menos 2 caracteres."),
  abbreviation: z
    .string()
    .trim()
    .min(1, "La abreviatura es obligatoria.")
    .max(12),
  is_active: booleanField,
});

const qbUnitDimensionSchema = z.object({
  code: qbCodeSchema,
  name: z.string().trim().min(2, "El nombre debe tener al menos 2 caracteres."),
  base_unit_code: qbCodeSchema,
  is_active: booleanField,
  sort_order: z.coerce
    .number()
    .int("El orden debe ser un entero.")
    .min(0, "El orden no puede ser negativo."),
});

const qbUnitSchema = z.object({
  dimension_id: z.uuid("Selecciona una dimension."),
  code: qbCodeSchema,
  name: z.string().trim().min(2, "El nombre debe tener al menos 2 caracteres."),
  symbol: z.string().trim().min(1, "El simbolo es obligatorio.").max(24),
  conversion_factor_to_base: z.coerce
    .number()
    .finite("El factor debe ser valido.")
    .positive("El factor debe ser mayor a cero."),
  is_base: booleanField,
  is_active: booleanField,
  sort_order: z.coerce
    .number()
    .int("El orden debe ser un entero.")
    .min(0, "El orden no puede ser negativo."),
});

const qbProductUnitSettingsSchema = z
  .object({
    product_id: z.uuid("Selecciona un producto."),
    base_inventory_unit_id: z.uuid("Selecciona la unidad base de inventario."),
    base_price_unit_id: z.uuid("Selecciona la unidad base de precio."),
    is_visible_in_qb_catalog: booleanField,
    is_classifiable: booleanField,
    classification_mode: z.enum(QB_CLASSIFICATION_MODES),
    is_qb_active: booleanField,
    internal_notes: optionalText,
    notes: optionalText,
  })
  .superRefine((settings, context) => {
    if (settings.is_classifiable || settings.classification_mode === "none")
      return;

    context.addIssue({
      code: "custom",
      path: ["classification_mode"],
      message: "Un producto no clasificable debe usar modo none.",
    });
  });

const qbProductBasePriceSchema = z.object({
  product_id: z.uuid("Producto invalido."),
  expected_price: z.preprocess(
    (value) => (typeof value === "string" && value.trim() ? value : null),
    z.coerce.number().finite().nonnegative().nullable(),
  ),
  new_price: z.preprocess(
    (value) => (typeof value === "string" && value.trim() ? value : null),
    z.coerce
      .number()
      .finite()
      .positive("El precio debe ser mayor a cero.")
      .nullable(),
  ),
  remove_price: booleanField,
  confirm_replacement: z.preprocess(
    (value) => value === "true" || value === "on",
    z.boolean(),
  ),
});

const qbProductPricingSchema = qbProductBasePriceSchema.extend({
  price_unit_id: z.uuid("Selecciona una unidad de precio."),
  expected_price_unit_id: optionalUuid,
});

const qbProductPresentationSchema = z
  .object({
    product_id: z.uuid("Selecciona un producto."),
    name: z
      .string()
      .trim()
      .min(2, "El nombre debe tener al menos 2 caracteres."),
    symbol: z.string().trim().min(1, "El simbolo es obligatorio.").max(24),
    contained_quantity: z.coerce
      .number()
      .finite("La cantidad contenida debe ser valida.")
      .positive("La cantidad contenida debe ser mayor a cero."),
    contained_unit_id: z.uuid("Selecciona la unidad contenida."),
    base_quantity: z.coerce
      .number()
      .finite("La equivalencia base debe ser valida.")
      .positive("La equivalencia base debe ser mayor a cero."),
    base_unit_id: z.uuid("Selecciona la unidad base."),
    conversion_factor_to_base: z.coerce
      .number()
      .finite("El factor debe ser valido.")
      .positive("El factor debe ser mayor a cero."),
    allow_purchase: booleanField,
    allow_order: booleanField,
    allow_sale: booleanField,
    allow_inventory: booleanField,
    is_active: booleanField,
    sort_order: z.coerce
      .number()
      .int("El orden debe ser un entero.")
      .min(0, "El orden no puede ser negativo."),
    notes: optionalText,
  })
  .superRefine((presentation, context) => {
    if (
      presentation.allow_purchase ||
      presentation.allow_order ||
      presentation.allow_sale ||
      presentation.allow_inventory
    ) {
      return;
    }

    context.addIssue({
      code: "custom",
      path: ["allow_purchase"],
      message: "Selecciona al menos un contexto para esta presentacion.",
    });
  });

const qbProductAllowedUnitSchema = z
  .object({
    product_id: z.uuid("Selecciona un producto."),
    usage_context: z.enum(QB_ALLOWED_UNIT_CONTEXTS),
    unit_id: optionalUuid,
    presentation_id: optionalUuid,
    is_default: booleanField,
    quantity_step: optionalPositiveNumber,
    min_quantity: optionalPositiveNumber,
    is_active: booleanField,
    sort_order: z.coerce
      .number()
      .int("El orden debe ser un entero.")
      .min(0, "El orden no puede ser negativo."),
    notes: optionalText,
  })
  .superRefine((allowedUnit, context) => {
    const selectedTargets =
      Number(Boolean(allowedUnit.unit_id)) +
      Number(Boolean(allowedUnit.presentation_id));

    if (selectedTargets === 1) return;

    context.addIssue({
      code: "custom",
      path: ["unit_id"],
      message:
        "Selecciona una unidad universal o una presentacion, pero no ambas.",
    });
  });

const classificationOutputIdsSchema = z
  .array(z.uuid("La seleccion contiene un producto invalido."))
  .min(1, "Selecciona al menos un producto resultante.")
  .max(20, "Puedes configurar hasta veinte productos resultantes.")
  .refine(
    (ids) => new Set(ids).size === ids.length,
    "No puedes repetir un producto resultante.",
  );

function normalizeCatalogSlug(value: string) {
  return value
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "");
}

function getCategoryPayload(category: z.infer<typeof catalogSchema>) {
  const catalogSlug = normalizeCatalogSlug(
    category.catalog_slug ?? category.name,
  );

  return {
    success: true as const,
    data: {
      ...category,
      catalog_slug: catalogSlug || null,
    },
  };
}

async function assertCanMutateProducts() {
  const auth = await requireAuthenticatedUser();

  if (auth.user.role !== "administrador") {
    return {
      allowed: false as const,
      message: "Solo un administrador puede configurar productos.",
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

async function assertCanManageBasePrices() {
  const auth = await requireAuthenticatedUser();

  if (auth.user.role !== "administrador") {
    return {
      allowed: false as const,
      message: "Solo un administrador puede cambiar precios base.",
    };
  }

  const supabase = await createSupabaseServerClient();

  if (!supabase) {
    return {
      allowed: false as const,
      message: "Supabase no esta configurado.",
    };
  }

  return { allowed: true as const, supabase };
}

function parseId(formData: FormData) {
  const id = formData.get("id");
  return typeof id === "string" ? id : "";
}

function revalidateProducts() {
  revalidatePath("/productos");
  revalidatePath("/catalogo");
}

function revalidateQbParametrization() {
  revalidatePath("/productos");
  revalidatePath("/parametrizacion");
  revalidatePath("/ingresos");
}

function revalidateQbClassification() {
  revalidatePath("/productos");
  revalidatePath("/ingresos");
}

export async function createProductAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanMutateProducts();

  if (!access.allowed) return { success: false, message: access.message };

  const fields = Object.fromEntries(formData);
  const parsed = productSchema.safeParse({
    ...fields,
    base_unit_id: fields.base_unit_id || fields.inventory_unit_id,
    price_unit_id: fields.price_unit_id || fields.inventory_unit_id,
  });

  if (!parsed.success) {
    return {
      success: false,
      message:
        parsed.error.issues[0]?.message ?? "Revisa los datos del producto.",
    };
  }

  const unitValidationError = await validatePhysicalProductUnits(
    access.supabase,
    [
      parsed.data.base_unit_id,
      parsed.data.inventory_unit_id,
      parsed.data.price_unit_id,
    ],
  );
  if (unitValidationError) {
    return { success: false, message: unitValidationError };
  }

  const productId = crypto.randomUUID();
  let uploaded: Awaited<ReturnType<typeof uploadProductImage>> = {
    path: null,
    publicUrl: null,
  };
  try {
    uploaded = await uploadProductImage(
      access.supabase,
      productId,
      formData.get("image_file"),
    );
  } catch (error) {
    return {
      success: false,
      message:
        error instanceof Error
          ? error.message
          : "No se pudo validar la fotografía.",
    };
  }

  const { error } = await access.supabase.rpc("save_qb_product_with_units", {
    p_product_id: productId,
    p_create: true,
    p_name: parsed.data.name,
    p_sku: parsed.data.sku,
    p_category_id: parsed.data.category_id ?? null,
    p_base_unit_id: parsed.data.base_unit_id,
    p_inventory_unit_id: parsed.data.inventory_unit_id,
    p_price_unit_id: parsed.data.price_unit_id,
    p_stock_min: parsed.data.stock_min,
    p_supplier_name: parsed.data.supplier_name,
    p_image_url: uploaded.publicUrl,
    p_requires_classification: parsed.data.requires_classification,
    p_is_sellable: parsed.data.is_sellable,
    p_catalog_description: parsed.data.catalog_description,
    p_catalog_sort_order: parsed.data.catalog_sort_order,
    p_catalog_min_quantity: parsed.data.catalog_min_quantity,
    p_catalog_quantity_step: parsed.data.catalog_quantity_step,
    p_is_active: parsed.data.is_active,
    p_matrix_color: parsed.data.matrix_color.toUpperCase(),
    p_controls_actual_weight: parsed.data.controls_actual_weight,
  });

  if (error) {
    if (uploaded.path)
      await access.supabase.storage
        .from(PRODUCT_IMAGE_BUCKET)
        .remove([uploaded.path]);
    return { success: false, message: productMutationError(error.message) };
  }

  revalidateProducts();
  return { success: true, message: "Producto creado correctamente.", productName: parsed.data.name };
}

export async function updateProductAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanMutateProducts();

  if (!access.allowed) return { success: false, message: access.message };

  const id = parseId(formData);
  const parsed = productSchema.safeParse(Object.fromEntries(formData));

  if (!z.uuid().safeParse(id).success) {
    return { success: false, message: "Producto invalido." };
  }

  if (!parsed.success) {
    return {
      success: false,
      message:
        parsed.error.issues[0]?.message ?? "Revisa los datos del producto.",
    };
  }

  const unitValidationError = await validatePhysicalProductUnits(
    access.supabase,
    [
      parsed.data.base_unit_id,
      parsed.data.inventory_unit_id,
      parsed.data.price_unit_id,
    ],
  );
  if (unitValidationError) {
    return { success: false, message: unitValidationError };
  }

  const existingProductResult = await access.supabase
    .from("products")
    .select("image_url")
    .eq("id", id)
    .maybeSingle<{ image_url: string | null }>();

  if (existingProductResult.error || !existingProductResult.data) {
    return {
      success: false,
      message: "No se pudo cargar el producto que deseas editar.",
    };
  }

  const existingImageUrl = existingProductResult.data.image_url;
  let uploaded: Awaited<ReturnType<typeof uploadProductImage>> = {
    path: null,
    publicUrl: null,
  };
  try {
    uploaded = await uploadProductImage(
      access.supabase,
      id,
      formData.get("image_file"),
    );
  } catch (error) {
    return {
      success: false,
      message:
        error instanceof Error
          ? error.message
          : "No se pudo validar la fotografía.",
    };
  }

  const { error } = await access.supabase.rpc("save_qb_product_with_units", {
    p_product_id: id,
    p_create: false,
    p_name: parsed.data.name,
    p_sku: parsed.data.sku,
    p_category_id: parsed.data.category_id ?? null,
    p_base_unit_id: parsed.data.base_unit_id,
    p_inventory_unit_id: parsed.data.inventory_unit_id,
    p_price_unit_id: parsed.data.price_unit_id,
    p_stock_min: parsed.data.stock_min,
    p_supplier_name: parsed.data.supplier_name,
    p_image_url: uploaded.publicUrl ?? existingImageUrl,
    p_requires_classification: parsed.data.requires_classification,
    p_is_sellable: parsed.data.is_sellable,
    p_catalog_description: parsed.data.catalog_description,
    p_catalog_sort_order: parsed.data.catalog_sort_order,
    p_catalog_min_quantity: parsed.data.catalog_min_quantity,
    p_catalog_quantity_step: parsed.data.catalog_quantity_step,
    p_is_active: parsed.data.is_active,
    p_matrix_color: parsed.data.matrix_color.toUpperCase(),
    p_controls_actual_weight: parsed.data.controls_actual_weight,
  });

  if (error) {
    if (uploaded.path)
      await access.supabase.storage
        .from(PRODUCT_IMAGE_BUCKET)
        .remove([uploaded.path]);
    return { success: false, message: productMutationError(error.message) };
  }

  const previousPath = productImagePath(existingImageUrl);
  if (uploaded.path && previousPath && previousPath !== uploaded.path) {
    await access.supabase.storage
      .from(PRODUCT_IMAGE_BUCKET)
      .remove([previousPath]);
  }

  revalidateProducts();
  return { success: true, message: "Producto actualizado correctamente." };
}

export async function deactivateProductAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanMutateProducts();

  if (!access.allowed) return { success: false, message: access.message };

  const id = parseId(formData);

  if (!z.uuid().safeParse(id).success) {
    return { success: false, message: "Producto invalido." };
  }

  const { error } = await access.supabase
    .from("products")
    .update({ is_active: false })
    .eq("id", id);

  if (error) return { success: false, message: error.message };

  await writeAuditLog({
    supabase: access.supabase,
    userId: access.userId,
    action: "deactivate_product",
    entityType: "product",
    entityId: id,
  });

  revalidateProducts();
  return { success: true, message: "Producto desactivado correctamente." };
}

export async function deleteProductPermanentlyAction(
  _previousState: ActionState & { auditId?: string },
  formData: FormData,
): Promise<ActionState & { auditId?: string }> {
  const access = await assertCanMutateProducts();
  if (!access.allowed) return { success: false, message: access.message };
  const parsed = z.object({ id: z.uuid(), confirmation: z.literal("ELIMINAR") })
    .safeParse(Object.fromEntries(formData));
  if (!parsed.success) return { success: false, message: "Confirma escribiendo ELIMINAR." };
  const { data, error } = await access.supabase.rpc("admin_delete_product_if_unused", {
    p_product_id: parsed.data.id,
    p_confirmation: parsed.data.confirmation,
  });
  if (error) return { success: false, message: error.message };
  const result = data as { status?: string; message?: string; audit_id?: string; image_url?: string | null } | null;
  if (result?.status !== "deleted" || !result.audit_id) {
    return { success: false, message: result?.message ?? "No se pudo eliminar el producto." };
  }

  const cleanup = await cleanupDeletedProductImage(access.supabase, result.audit_id, result.image_url ?? null);
  revalidateProducts();
  return {
    success: true,
    message: cleanup.success ? "Producto eliminado definitivamente." : "Producto eliminado. La fotografía requiere limpieza; puedes reintentarlo en la sección de fotografías pendientes.",
    auditId: cleanup.success ? undefined : result.audit_id,
  };
}

async function cleanupDeletedProductImage(
  supabase: NonNullable<Awaited<ReturnType<typeof createSupabaseServerClient>>>,
  auditId: string,
  imageUrl: string | null,
) {
  const record = await supabase.from("product_deletion_audit")
    .select("original_image_url,image_cleanup_status")
    .eq("id", auditId).maybeSingle();
  if (record.error || !record.data) return { success: false };
  const originalUrl = imageUrl ?? record.data.original_image_url;
  const path = productImagePath(originalUrl);
  if (!path) {
    const result = await supabase.rpc("admin_update_product_image_cleanup", {
      p_audit_id: auditId, p_status: originalUrl ? "failed" : "not_applicable",
      p_error: originalUrl ? "La URL no corresponde a una ruta administrada y verificable del bucket de productos." : null,
    });
    return { success: !result.error && !originalUrl };
  }
  if (!/^[0-9a-f-]{36}\/[0-9a-f-]{36}\.(jpg|png|webp)$/i.test(path)) {
    await supabase.rpc("admin_update_product_image_cleanup", {
      p_audit_id: auditId, p_status: "failed", p_error: "La ruta almacenada no coincide con el formato seguro de imágenes de QB; no se eliminó ningún archivo.",
    });
    return { success: false };
  }
  const shared = await supabase.from("products").select("id", { count: "exact", head: true }).eq("image_url", originalUrl);
  if (shared.error) {
    await supabase.rpc("admin_update_product_image_cleanup", { p_audit_id: auditId, p_status: "failed", p_error: "No se pudo comprobar si otro producto comparte la fotografía." });
    return { success: false };
  }
  if ((shared.count ?? 0) > 0) {
    const result = await supabase.rpc("admin_update_product_image_cleanup", { p_audit_id: auditId, p_status: "shared", p_error: null });
    return { success: !result.error };
  }
  const removed = await supabase.storage.from(PRODUCT_IMAGE_BUCKET).remove([path]);
  if (removed.error) {
    // Storage removal is idempotent from the application's perspective: a
    // retry after the file was removed but before the audit update succeeded
    // should complete the audit instead of becoming permanently stuck.
    const [folder, filename] = path.split("/");
    const existing = await supabase.storage.from(PRODUCT_IMAGE_BUCKET).list(folder, {
      search: filename,
      limit: 100,
    });
    if (!existing.error && !existing.data.some((item) => item.name === filename)) {
      const result = await supabase.rpc("admin_update_product_image_cleanup", {
        p_audit_id: auditId, p_status: "cleaned", p_error: null,
      });
      return { success: !result.error };
    }
    await supabase.rpc("admin_update_product_image_cleanup", { p_audit_id: auditId, p_status: "failed", p_error: existing.error?.message ?? removed.error.message });
    return { success: false };
  }
  const result = await supabase.rpc("admin_update_product_image_cleanup", { p_audit_id: auditId, p_status: "cleaned", p_error: null });
  return { success: !result.error };
}

export async function retryDeletedProductImageCleanupAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanMutateProducts();
  if (!access.allowed) return { success: false, message: access.message };
  const auditId = formData.get("audit_id");
  if (typeof auditId !== "string" || !z.uuid().safeParse(auditId).success) {
    return { success: false, message: "Registro de limpieza inválido." };
  }
  const cleanup = await cleanupDeletedProductImage(access.supabase, auditId, null);
  revalidateProducts();
  return cleanup.success
    ? { success: true, message: "Limpieza de fotografía completada." }
    : { success: false, message: "No se completó la limpieza. La auditoría conserva el motivo y puedes reintentar." };
}

export async function createCategoryAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanMutateProducts();

  if (!access.allowed) return { success: false, message: access.message };

  const parsed = catalogSchema.safeParse(Object.fromEntries(formData));

  if (!parsed.success) {
    return {
      success: false,
      message:
        parsed.error.issues[0]?.message ?? "Revisa los datos de la categoria.",
    };
  }

  const payload = getCategoryPayload(parsed.data);

  const { error } = await access.supabase
    .from("product_categories")
    .insert(payload.data);

  if (error) return { success: false, message: error.message };

  revalidateProducts();
  return { success: true, message: "Categoria creada correctamente." };
}

export async function updateCategoryAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanMutateProducts();

  if (!access.allowed) return { success: false, message: access.message };

  const id = parseId(formData);
  const parsed = catalogSchema.safeParse(Object.fromEntries(formData));

  if (!z.uuid().safeParse(id).success) {
    return { success: false, message: "Categoria invalida." };
  }

  if (!parsed.success) {
    return {
      success: false,
      message:
        parsed.error.issues[0]?.message ?? "Revisa los datos de la categoria.",
    };
  }

  const payload = getCategoryPayload(parsed.data);

  const { error } = await access.supabase
    .from("product_categories")
    .update(payload.data)
    .eq("id", id);

  if (error) return { success: false, message: error.message };

  revalidateProducts();
  return { success: true, message: "Categoria actualizada correctamente." };
}

export async function deleteCategoryAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanMutateProducts();

  if (!access.allowed) return { success: false, message: access.message };

  const id = parseId(formData);

  if (!z.string().uuid().safeParse(id).success) {
    return { success: false, message: "Categoria invalida." };
  }

  // Desasociar productos explicitamente para que queden como Sin categoria
  const { error: updateError } = await access.supabase
    .from("products")
    .update({ category_id: null })
    .eq("category_id", id);

  if (updateError) {
    return {
      success: false,
      message: "No se pudieron desasociar los productos de la categoria.",
    };
  }

  const { error } = await access.supabase
    .from("product_categories")
    .delete()
    .eq("id", id);

  if (error) return { success: false, message: error.message };

  revalidateProducts();
  return {
    success: true,
    message: "Categoria eliminada correctamente. Los productos quedaron sin categoria.",
  };
}

export async function createUnitAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanMutateProducts();

  if (!access.allowed) return { success: false, message: access.message };

  const parsed = unitSchema.safeParse(Object.fromEntries(formData));

  if (!parsed.success) {
    return {
      success: false,
      message:
        parsed.error.issues[0]?.message ?? "Revisa los datos de la unidad.",
    };
  }

  const { error } = await access.supabase
    .from("units_of_measure")
    .insert(parsed.data);

  if (error) return { success: false, message: error.message };

  revalidateProducts();
  return { success: true, message: "Unidad creada correctamente." };
}

export async function updateUnitAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanMutateProducts();

  if (!access.allowed) return { success: false, message: access.message };

  const id = parseId(formData);
  const parsed = unitSchema.safeParse(Object.fromEntries(formData));

  if (!z.uuid().safeParse(id).success) {
    return { success: false, message: "Unidad invalida." };
  }

  if (!parsed.success) {
    return {
      success: false,
      message:
        parsed.error.issues[0]?.message ?? "Revisa los datos de la unidad.",
    };
  }

  const { error } = await access.supabase
    .from("units_of_measure")
    .update(parsed.data)
    .eq("id", id);

  if (error) return { success: false, message: error.message };

  revalidateProducts();
  return { success: true, message: "Unidad actualizada correctamente." };
}

export async function createQbUnitDimensionAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanMutateProducts();

  if (!access.allowed) return { success: false, message: access.message };

  const parsed = qbUnitDimensionSchema.safeParse(Object.fromEntries(formData));

  if (!parsed.success) {
    return {
      success: false,
      message:
        parsed.error.issues[0]?.message ?? "Revisa los datos de la dimension.",
    };
  }

  const { error } = await access.supabase.from("qb_unit_dimensions").insert({
    ...parsed.data,
    created_by: access.userId,
    updated_by: access.userId,
  });

  if (error) return { success: false, message: error.message };

  revalidateQbParametrization();
  return { success: true, message: "Dimension QB creada correctamente." };
}

export async function updateQbUnitDimensionAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanMutateProducts();

  if (!access.allowed) return { success: false, message: access.message };

  const id = parseId(formData);
  const parsed = qbUnitDimensionSchema.safeParse(Object.fromEntries(formData));

  if (!z.uuid().safeParse(id).success) {
    return { success: false, message: "Dimension QB invalida." };
  }

  if (!parsed.success) {
    return {
      success: false,
      message:
        parsed.error.issues[0]?.message ?? "Revisa los datos de la dimension.",
    };
  }

  const { error } = await access.supabase
    .from("qb_unit_dimensions")
    .update({ ...parsed.data, updated_by: access.userId })
    .eq("id", id);

  if (error) return { success: false, message: error.message };

  revalidateQbParametrization();
  return { success: true, message: "Dimension QB actualizada correctamente." };
}

export async function createQbUnitAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanMutateProducts();

  if (!access.allowed) return { success: false, message: access.message };

  const parsed = qbUnitSchema.safeParse(Object.fromEntries(formData));

  if (!parsed.success) {
    return {
      success: false,
      message:
        parsed.error.issues[0]?.message ?? "Revisa los datos de la unidad QB.",
    };
  }

  const { error } = await access.supabase.from("qb_units").insert({
    ...parsed.data,
    created_by: access.userId,
    updated_by: access.userId,
  });

  if (error) return { success: false, message: error.message };

  revalidateQbParametrization();
  return { success: true, message: "Unidad QB creada correctamente." };
}

export async function updateQbUnitAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanMutateProducts();

  if (!access.allowed) return { success: false, message: access.message };

  const id = parseId(formData);
  const parsed = qbUnitSchema.safeParse(Object.fromEntries(formData));

  if (!z.uuid().safeParse(id).success) {
    return { success: false, message: "Unidad QB invalida." };
  }

  if (!parsed.success) {
    return {
      success: false,
      message:
        parsed.error.issues[0]?.message ?? "Revisa los datos de la unidad QB.",
    };
  }

  const { error } = await access.supabase
    .from("qb_units")
    .update({ ...parsed.data, updated_by: access.userId })
    .eq("id", id);

  if (error) return { success: false, message: error.message };

  revalidateQbParametrization();
  return { success: true, message: "Unidad QB actualizada correctamente." };
}

export async function updateCatalogVisibilityAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanMutateProducts();
  if (!access.allowed) return { success: false, message: access.message };

  const parsed = z.object({
    product_id: z.uuid(),
    visibility: z.enum(["visible", "hidden"]),
  }).safeParse(Object.fromEntries(formData));
  if (!parsed.success) return { success: false, message: "Selección inválida." };

  const { error } = await access.supabase.from("qb_product_unit_settings")
    .update({
      is_visible_in_qb_catalog: parsed.data.visibility === "visible",
      updated_by: access.userId,
    })
    .eq("product_id", parsed.data.product_id)
    .select("product_id").single();
  if (error) return { success: false, message: error.message };

  revalidatePath("/productos");
  revalidatePath("/pedidos");
  return { success: true, message: "Visibilidad del catálogo guardada." };
}

export async function upsertQbProductUnitSettingsAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanMutateProducts();

  if (!access.allowed) return { success: false, message: access.message };

  const parsed = qbProductUnitSettingsSchema.safeParse(
    Object.fromEntries(formData),
  );

  if (!parsed.success) {
    return {
      success: false,
      message:
        parsed.error.issues[0]?.message ??
        "Revisa la unidad base parametrica del producto.",
    };
  }

  const unitValidationError = await validatePhysicalProductUnits(
    access.supabase,
    [
      parsed.data.base_inventory_unit_id,
      parsed.data.base_price_unit_id,
    ],
  );
  if (unitValidationError) {
    return { success: false, message: unitValidationError };
  }

  const { data: existingRow, error: lookupError } = await access.supabase
    .from("qb_product_unit_settings")
    .select("product_id, base_sale_price")
    .eq("product_id", parsed.data.product_id)
    .maybeSingle<{ product_id: string; base_sale_price: number | null }>();

  if (lookupError) return { success: false, message: lookupError.message };

  const payload = {
    product_id: parsed.data.product_id,
    base_unit_id: parsed.data.base_inventory_unit_id,
    inventory_unit_id: parsed.data.base_inventory_unit_id,
    base_inventory_unit_id: parsed.data.base_inventory_unit_id,
    base_price_unit_id: parsed.data.base_price_unit_id,
    base_sale_price: existingRow?.base_sale_price ?? null,
    is_visible_in_qb_catalog: parsed.data.is_visible_in_qb_catalog,
    is_classifiable: parsed.data.is_classifiable,
    classification_mode: parsed.data.is_classifiable
      ? parsed.data.classification_mode
      : "none",
    is_qb_active: parsed.data.is_qb_active,
    internal_notes: parsed.data.internal_notes,
    notes: parsed.data.notes,
    updated_by: access.userId,
  };

  const { error } = existingRow
    ? await access.supabase
        .from("qb_product_unit_settings")
        .update(payload)
        .eq("product_id", parsed.data.product_id)
    : await access.supabase.from("qb_product_unit_settings").insert({
        ...payload,
        created_by: access.userId,
      });

  if (error) return { success: false, message: error.message };

  revalidateQbParametrization();
  return { success: true, message: "Producto QB guardado correctamente." };
}

export async function setQbProductPhysicalUnitSafelyAction(
  _previousState: ActionState,
  formData: FormData,
) {
  void _previousState;
  const access = await assertCanMutateProducts();
  if (!access.allowed) return { success: false, message: access.message };

  if (formData.get("mode") === "legacy_regularization") {
    const parsedLegacy = z.object({
      product_id: z.uuid(),
      legacy_unit_id: z.uuid(),
      confirmation: z.literal("REGULARIZAR"),
    }).safeParse(Object.fromEntries(formData));
    if (!parsedLegacy.success) return { success: false, message: "Confirma la regularización y selecciona KG o L." };
    const { data, error } = await access.supabase.rpc("admin_regularize_legacy_product_units", {
      p_product_id: parsedLegacy.data.product_id,
      p_target_unit_id: parsedLegacy.data.legacy_unit_id,
      p_confirmation: parsedLegacy.data.confirmation,
    });
    if (error) return { success: false, message: error.message };
    const result = data as { status?: string } | null;
    if (!result || !["regularized", "already_regularized"].includes(result.status ?? "")) return { success: false, message: "No se confirmó la regularización." };
    revalidateProducts();
    revalidateQbParametrization();
    revalidatePath("/stock");
    revalidatePath("/ingresos/compras-almacen");
    return { success: true, message: result.status === "already_regularized" ? "Este producto ya estaba regularizado; no se duplicó ninguna asociación." : "Unidades heredadas retiradas y nueva unidad física auditada." };
  }

  const parsed = z.object({
    product_id: z.uuid(),
    unit_id: z.uuid(),
    confirmation: z.literal("CORREGIR"),
  }).safeParse(Object.fromEntries(formData));
  if (!parsed.success) return { success: false, message: "Confirma la corrección y selecciona una unidad física." };

  const { data, error } = await access.supabase.rpc("set_qb_product_physical_unit_if_safe", {
    p_product_id: parsed.data.product_id,
    p_unit_id: parsed.data.unit_id,
  });
  if (error) return { success: false, message: error.message };
  if (!data) return { success: false, message: "No se confirmó la corrección de unidad." };

  revalidateProducts();
  revalidateQbParametrization();
  revalidatePath("/stock");
  revalidatePath("/ingresos/compras-almacen");
  return { success: true, message: "Unidad física corregida y auditada." };
}

export async function updateQbProductBasePriceAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanManageBasePrices();
  if (!access.allowed) return { success: false, message: access.message };

  const parsed = qbProductBasePriceSchema.safeParse(
    Object.fromEntries(formData),
  );
  if (!parsed.success) {
    return {
      success: false,
      message: parsed.error.issues[0]?.message ?? "Revisa el precio base.",
    };
  }

  const input = parsed.data;
  if (!input.remove_price && input.new_price === null) {
    return { success: false, message: "Ingresa un precio positivo." };
  }
  if (
    input.new_price !== null &&
    Math.abs(input.new_price * 100 - Math.round(input.new_price * 100)) >
      0.00000001
  ) {
    return {
      success: false,
      message: "El precio admite como maximo dos decimales.",
    };
  }
  if (
    !input.remove_price &&
    input.expected_price !== null &&
    !input.confirm_replacement
  ) {
    return {
      success: false,
      message: "Confirma el reemplazo del precio actual.",
    };
  }

  if (!input.remove_price) {
    const { data: settings, error: settingsError } = await access.supabase
      .from("qb_product_unit_settings")
      .select(
        "base_unit_id, inventory_unit_id, base_inventory_unit_id, base_price_unit_id",
      )
      .eq("product_id", input.product_id)
      .maybeSingle<{
        base_unit_id: string;
        inventory_unit_id: string | null;
        base_inventory_unit_id: string | null;
        base_price_unit_id: string | null;
      }>();

    if (settingsError || !settings) {
      return {
        success: false,
        message: "Guarda primero las unidades físicas del producto.",
      };
    }

    const unitValidationError = await validatePhysicalProductUnits(
      access.supabase,
      [
        settings.base_unit_id,
        settings.base_inventory_unit_id ??
          settings.inventory_unit_id ??
          settings.base_unit_id,
        settings.base_price_unit_id ?? settings.base_unit_id,
      ],
    );
    if (unitValidationError) {
      return { success: false, message: unitValidationError };
    }
  }

  const { data, error } = await access.supabase.rpc(
    "update_qb_product_base_price",
    {
      p_product_id: input.product_id,
      p_new_price: input.remove_price ? null : input.new_price,
      p_expected_price: input.expected_price,
      p_remove_price: input.remove_price,
    },
  );

  if (error) {
    const messages: Record<string, string> = {
      QB_PRICE_CONCURRENT_CHANGE:
        "El precio cambio mientras editabas. Actualiza la pagina y revisalo nuevamente.",
      QB_PRICE_INVALID:
        "El precio debe ser positivo y tener como maximo dos decimales.",
      QB_PRICE_PRODUCT_INACTIVE:
        "No se puede actualizar el precio de un producto inactivo.",
      QB_PRICE_UNIT_INVALID:
        "La unidad de precio no es valida para este producto.",
      QB_PRICE_ADMIN_REQUIRED:
        "Solo un administrador puede cambiar precios base.",
    };
    const code = Object.keys(messages).find((candidate) =>
      error.message.includes(candidate),
    );
    return {
      success: false,
      message: code ? messages[code] : "No se pudo actualizar el precio base.",
    };
  }

  const result = data as { status?: string } | null;
  revalidateProducts();
  revalidatePath("/pedidos");
  return {
    success: true,
    message:
      result?.status === "removed"
        ? "Precio retirado correctamente."
        : "Precio actualizado correctamente.",
  };
}

export async function updateQbProductPricingAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanManageBasePrices();
  if (!access.allowed) return { success: false, message: access.message };

  const parsed = qbProductPricingSchema.safeParse(Object.fromEntries(formData));
  if (!parsed.success) {
    return {
      success: false,
      message:
        parsed.error.issues[0]?.message ??
        "Revisa la unidad y el precio base.",
    };
  }

  const input = parsed.data;
  if (!input.remove_price && input.new_price === null) {
    return { success: false, message: "Ingresa un precio positivo." };
  }
  if (
    input.new_price !== null &&
    Math.abs(input.new_price * 100 - Math.round(input.new_price * 100)) >
      0.00000001
  ) {
    return {
      success: false,
      message: "El precio admite como máximo dos decimales.",
    };
  }
  if (
    !input.remove_price &&
    input.expected_price !== null &&
    !input.confirm_replacement
  ) {
    return {
      success: false,
      message: "Confirma el reemplazo del precio actual.",
    };
  }

  if (!input.remove_price) {
    const { data: settings, error: settingsError } = await access.supabase
      .from("qb_product_unit_settings")
      .select("base_unit_id, inventory_unit_id, base_inventory_unit_id")
      .eq("product_id", input.product_id)
      .maybeSingle<{
        base_unit_id: string;
        inventory_unit_id: string | null;
        base_inventory_unit_id: string | null;
      }>();

    if (settingsError || !settings) {
      return {
        success: false,
        message: "Guarda primero las unidades físicas del producto.",
      };
    }

    const unitValidationError = await validatePhysicalProductUnits(
      access.supabase,
      [
        settings.base_unit_id,
        settings.base_inventory_unit_id ??
          settings.inventory_unit_id ??
          settings.base_unit_id,
        input.price_unit_id,
      ],
    );
    if (unitValidationError) {
      return { success: false, message: unitValidationError };
    }
  }

  const { data, error } = await access.supabase.rpc(
    "update_qb_product_pricing_v2",
    {
      p_product_id: input.product_id,
      p_price_unit_id: input.price_unit_id,
      p_new_price: input.remove_price ? null : input.new_price,
      p_expected_price: input.expected_price,
      p_expected_price_unit_id: input.expected_price_unit_id,
      p_remove_price: input.remove_price,
    },
  );

  if (error) {
    const messages: Record<string, string> = {
      QB_PRICE_CONCURRENT_CHANGE:
        "El precio o su unidad cambió mientras editabas. Actualiza la página y revísalo nuevamente.",
      QB_PRICE_INVALID:
        "El precio debe ser positivo y tener como máximo dos decimales.",
      QB_PRICE_PRODUCT_INACTIVE:
        "No se puede actualizar el precio de un producto inactivo.",
      QB_PRICE_SETTINGS_NOT_FOUND:
        "Guarda primero las unidades del producto.",
      QB_PRICE_UNIT_INVALID:
        "La unidad de precio no es válida para este producto.",
      QB_WEIGHT_PRICE_REQUIRES_CONTROL:
        "Activa el control de peso real antes de usar una unidad de peso diferente a la unidad comercial.",
      QB_PRICE_ADMIN_REQUIRED:
        "Solo un administrador puede cambiar precios base.",
    };
    const code = Object.keys(messages).find((candidate) =>
      error.message.includes(candidate),
    );
    return {
      success: false,
      message: code ? messages[code] : "No se pudo actualizar el precio base.",
    };
  }

  const result = data as { status?: string } | null;
  revalidateProducts();
  revalidatePath("/pedidos");
  revalidatePath("/recibos");
  return {
    success: true,
    message:
      result?.status === "removed"
        ? "Precio retirado correctamente."
        : "Unidad y precio actualizados correctamente.",
  };
}

const qbProductAmountModeSchema = z.object({
  product_id: z.uuid("Producto inválido."),
  enabled: booleanField,
});

export async function setQbProductAmountModeAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanManageBasePrices();
  if (!access.allowed) return { success: false, message: access.message };

  const parsed = qbProductAmountModeSchema.safeParse(
    Object.fromEntries(formData),
  );
  if (!parsed.success) {
    return {
      success: false,
      message: parsed.error.issues[0]?.message ?? "Revisa la modalidad.",
    };
  }

  const { error } = await access.supabase.rpc("set_qb_product_amount_mode", {
    p_product_id: parsed.data.product_id,
    p_enabled: parsed.data.enabled,
  });

  if (error) {
    const messages: Record<string, string> = {
      QB_AMOUNT_ADMIN_REQUIRED:
        "Solo un administrador puede cambiar esta modalidad.",
      QB_AMOUNT_CONFIGURATION_REQUIRED:
        "Completa primero la configuración de unidades del producto.",
      QB_AMOUNT_PRODUCT_INACTIVE:
        "Activa el producto antes de habilitar pedidos por Bs.",
      QB_AMOUNT_NOT_SELLABLE:
        "Solo los productos vendibles pueden habilitar pedidos por Bs.",
      QB_AMOUNT_RECEIVING_ONLY:
        "Un producto exclusivo de recepción no puede venderse por Bs.",
      QB_AMOUNT_SETTINGS_INACTIVE:
        "Activa la configuración operativa del producto.",
      QB_AMOUNT_BASE_UNIT_REQUIRED:
        "Configura una unidad física de inventario.",
      QB_AMOUNT_PRICE_UNIT_REQUIRED: "Configura una unidad de precio.",
      QB_AMOUNT_PRICE_REQUIRED: "Registra un precio base positivo.",
      QB_AMOUNT_CONVERSION_INVALID:
        "Las unidades física y de precio deben tener una conversión válida.",
      QB_AMOUNT_ORDER_UNIT_REQUIRED:
        "Habilita la unidad de precio para pedidos.",
    };
    const code = Object.keys(messages).find((candidate) =>
      error.message.includes(candidate),
    );
    return {
      success: false,
      message: code
        ? messages[code]
        : "No se pudo cambiar la modalidad por Bs.",
    };
  }

  revalidateProducts();
  for (const path of [
    "/catalogo",
    "/catalogo/checkout",
    "/pedidos",
    "/mi-cuenta",
  ]) {
    revalidatePath(path);
  }
  return {
    success: true,
    message: parsed.data.enabled
      ? "Pedidos por importe en Bs habilitados."
      : "Pedidos por importe en Bs deshabilitados.",
  };
}

export async function createQbProductPresentationAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanMutateProducts();

  if (!access.allowed) return { success: false, message: access.message };

  const parsed = qbProductPresentationSchema.safeParse(
    Object.fromEntries(formData),
  );

  if (!parsed.success) {
    return {
      success: false,
      message:
        parsed.error.issues[0]?.message ??
        "Revisa los datos de la presentacion.",
    };
  }

  const unitValidationError = await validatePhysicalProductUnits(
    access.supabase,
    [parsed.data.contained_unit_id, parsed.data.base_unit_id],
  );
  if (unitValidationError) {
    return { success: false, message: unitValidationError };
  }

  const { data: settingsRow } = await access.supabase
    .from("qb_product_unit_settings")
    .select("base_unit_id, inventory_unit_id, base_inventory_unit_id")
    .eq("product_id", parsed.data.product_id)
    .maybeSingle<{
      base_unit_id: string;
      inventory_unit_id: string | null;
      base_inventory_unit_id: string | null;
    }>();
  const productInventoryUnitId =
    settingsRow?.base_inventory_unit_id ??
    settingsRow?.inventory_unit_id ??
    settingsRow?.base_unit_id ??
    null;
  if (productInventoryUnitId && parsed.data.base_unit_id !== productInventoryUnitId) {
    return {
      success: false,
      message:
        "La unidad base de la presentación debe coincidir exactamente con la unidad física de inventario del producto.",
    };
  }

  const { error } = await access.supabase
    .from("qb_product_presentations")
    .insert({
      ...parsed.data,
      created_by: access.userId,
      updated_by: access.userId,
    });

  if (error) return { success: false, message: error.message };

  revalidateQbParametrization();
  return { success: true, message: "Presentacion QB creada correctamente." };
}

export async function updateQbProductPresentationAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanMutateProducts();

  if (!access.allowed) return { success: false, message: access.message };

  const id = parseId(formData);
  const parsed = qbProductPresentationSchema.safeParse(
    Object.fromEntries(formData),
  );

  if (!z.uuid().safeParse(id).success) {
    return { success: false, message: "Presentacion QB invalida." };
  }

  if (!parsed.success) {
    return {
      success: false,
      message:
        parsed.error.issues[0]?.message ??
        "Revisa los datos de la presentacion.",
    };
  }

  const unitValidationError = await validatePhysicalProductUnits(
    access.supabase,
    [parsed.data.contained_unit_id, parsed.data.base_unit_id],
  );
  if (unitValidationError) {
    return { success: false, message: unitValidationError };
  }

  const { data: settingsRow } = await access.supabase
    .from("qb_product_unit_settings")
    .select("base_unit_id, inventory_unit_id, base_inventory_unit_id")
    .eq("product_id", parsed.data.product_id)
    .maybeSingle<{
      base_unit_id: string;
      inventory_unit_id: string | null;
      base_inventory_unit_id: string | null;
    }>();
  const productInventoryUnitId =
    settingsRow?.base_inventory_unit_id ??
    settingsRow?.inventory_unit_id ??
    settingsRow?.base_unit_id ??
    null;
  if (productInventoryUnitId && parsed.data.base_unit_id !== productInventoryUnitId) {
    return {
      success: false,
      message:
        "La unidad base de la presentación debe coincidir exactamente con la unidad física de inventario del producto.",
    };
  }

  const { error } = await access.supabase
    .from("qb_product_presentations")
    .update({ ...parsed.data, updated_by: access.userId })
    .eq("id", id);

  if (error) return { success: false, message: error.message };

  revalidateQbParametrization();
  return {
    success: true,
    message: "Presentacion QB actualizada correctamente.",
  };
}

export async function createQbProductAllowedUnitAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanMutateProducts();

  if (!access.allowed) return { success: false, message: access.message };

  const parsed = qbProductAllowedUnitSchema.safeParse(
    Object.fromEntries(formData),
  );

  if (!parsed.success) {
    return {
      success: false,
      message:
        parsed.error.issues[0]?.message ??
        "Revisa la unidad permitida del producto.",
    };
  }

  const compatibility = await validateAllowedUnitCompatibility(access.supabase, {
    productId: parsed.data.product_id,
    usageContext: parsed.data.usage_context,
    unitId: parsed.data.unit_id,
    presentationId: parsed.data.presentation_id,
    isActive: parsed.data.is_active,
  });
  if (!compatibility.ok) {
    return { success: false, message: compatibility.message };
  }

  const { error } = await access.supabase
    .from("qb_product_allowed_units")
    .insert({
      ...parsed.data,
      created_by: access.userId,
      updated_by: access.userId,
    });

  if (error) return { success: false, message: error.message };

  revalidateQbParametrization();
  return {
    success: true,
    message: compatibility.deferredWeight
      ? "Unidad permitida QB creada con medición de peso diferido para Preparación/Entrega."
      : "Unidad permitida QB creada correctamente.",
  };
}

export async function updateQbProductAllowedUnitAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanMutateProducts();

  if (!access.allowed) return { success: false, message: access.message };

  const id = parseId(formData);
  const parsed = qbProductAllowedUnitSchema.safeParse(
    Object.fromEntries(formData),
  );

  if (!z.uuid().safeParse(id).success) {
    return { success: false, message: "Unidad permitida QB invalida." };
  }

  if (!parsed.success) {
    return {
      success: false,
      message:
        parsed.error.issues[0]?.message ??
        "Revisa la unidad permitida del producto.",
    };
  }

  const compatibility = await validateAllowedUnitCompatibility(access.supabase, {
    productId: parsed.data.product_id,
    usageContext: parsed.data.usage_context,
    unitId: parsed.data.unit_id,
    presentationId: parsed.data.presentation_id,
    isActive: parsed.data.is_active,
  });
  if (!compatibility.ok) {
    return { success: false, message: compatibility.message };
  }

  const { error } = await access.supabase
    .from("qb_product_allowed_units")
    .update({ ...parsed.data, updated_by: access.userId })
    .eq("id", id);

  if (error) return { success: false, message: error.message };

  revalidateQbParametrization();
  return {
    success: true,
    message: compatibility.deferredWeight
      ? "Unidad permitida QB actualizada con medición de peso diferido para Preparación/Entrega."
      : "Unidad permitida QB actualizada correctamente.",
  };
}

export async function saveQbProductClassificationConfigurationAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanMutateProducts();

  if (!access.allowed) return { success: false, message: access.message };

  const sourceProductId = formData.get("source_product_id");
  const rawOutputProductIds = formData.get("output_product_ids");
  const parsedSourceProductId = z
    .uuid("El producto de recepcion no es valido.")
    .safeParse(sourceProductId);

  if (
    !parsedSourceProductId.success ||
    typeof rawOutputProductIds !== "string"
  ) {
    return {
      success: false,
      message:
        parsedSourceProductId.error?.issues[0]?.message ??
        "Revisa los productos resultantes.",
    };
  }

  let outputProductIds: unknown;
  try {
    outputProductIds = JSON.parse(rawOutputProductIds);
  } catch {
    return { success: false, message: "Revisa los productos resultantes." };
  }

  const parsedOutputProductIds =
    classificationOutputIdsSchema.safeParse(outputProductIds);
  if (!parsedOutputProductIds.success) {
    return {
      success: false,
      message:
        parsedOutputProductIds.error.issues[0]?.message ??
        "Revisa los productos resultantes.",
    };
  }

  const { error } = await access.supabase.rpc(
    "save_qb_product_classification_configuration",
    {
      p_source_product_id: parsedSourceProductId.data,
      p_output_product_ids: parsedOutputProductIds.data,
    },
  );

  if (error) {
    const safeMessages = [
      "Solo un administrador puede configurar productos resultantes.",
      "El producto de recepcion no existe o no esta activo.",
      "Configura el producto para clasificacion porcentual antes de guardar resultados.",
      "La unidad base del producto de recepcion no esta activa.",
      "Selecciona entre uno y veinte productos resultantes.",
      "El producto de recepcion no puede ser también un resultado.",
      "No puedes repetir un producto resultante.",
      "Cada producto resultante debe estar activo y usar una unidad de la misma dimension.",
      "La seleccion de productos resultantes no es valida.",
    ];
    const safeMessage = safeMessages.find((message) =>
      error.message.includes(message),
    );
    return {
      success: false,
      message:
        safeMessage ?? "No se pudo guardar la configuracion de clasificacion.",
    };
  }

  revalidateQbClassification();
  return {
    success: true,
    message: "Productos resultantes guardados correctamente.",
  };
}

export async function saveProductPresentationAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanMutateProducts();
  if (!access.allowed) return { success: false, message: access.message };
  const parsed = z.object({
    product_id: z.uuid(),
    id: z.uuid().optional(),
    expected_updated_at: z.iso.datetime({ offset: true }).optional(),
    name: z.string().trim().min(1).max(100),
    symbol: z.string().trim().min(1).max(24),
    quantity: z.coerce.number().min(0.000001).max(999999999),
  }).safeParse(Object.fromEntries(formData));
  if (!parsed.success) return { success: false, message: "Revisa los datos de la presentación." };
  const { data } = parsed;
  const { error } = await access.supabase.rpc("save_qb_product_presentation", {
    p_product_id: data.product_id,
    p_id: data.id ?? null,
    p_expected_updated_at: data.expected_updated_at ?? null,
    p_name: data.name,
    p_symbol: data.symbol,
    p_quantity: data.quantity,
    p_purchase: formData.has("purchase"),
    p_order: formData.has("order"),
    p_sale: formData.has("sale"),
    p_active: formData.has("active"),
  });
  if (error) return { success: false, message: error.message };

  revalidateQbParametrization();
  revalidatePath("/catalogo");
  revalidatePath("/pedidos");
  revalidatePath("/ingresos/compras-almacen");
  return { success: true, message: "Presentación guardada." };
}

export async function savePresentationTariffAction(
  _previousState: ActionState,
  formData: FormData,
): Promise<ActionState> {
  const access = await assertCanMutateProducts();
  if (!access.allowed) return { success: false, message: access.message };
  const id = z.uuid().safeParse(formData.get("presentation_id"));
  const amount = z.string().regex(/^(?:\d{1,10}(?:\.\d{1,4})?)?$/).safeParse(formData.get("amount"));
  if (!id.success || !amount.success || (amount.data && Number(amount.data) <= 0)) {
    return { success: false, message: "Revisa la tarifa comercial." };
  }
  const tariffs = access.supabase.from("qb_product_presentation_tariffs");
  const { error } = amount.data
    ? await tariffs.upsert({ presentation_id: id.data, amount: Number(amount.data) })
    : await tariffs.delete().eq("presentation_id", id.data);
  if (error) return { success: false, message: error.message };
  revalidatePath("/productos");
  return { success: true, message: "Tarifa guardada." };
}
