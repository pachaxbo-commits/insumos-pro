import "server-only";
import { getCommercialPurchaseObservations } from "@/lib/units/commercial-memory-data";
import { previousPurchaseEstimate } from "@/lib/units/commercial-memory";

import { unstable_noStore as noStore } from "next/cache";

import { createSupabaseServerClient } from "@/lib/supabase/server";
import { quantityUnitOptions } from "@/lib/operational-matrix/quantity-units";
import { resolveDeliveryOrigin } from "@/lib/operational-matrix/origin-distribution";
import { evaluateStoredOrderLineCompatibility, normalizeUnitToken } from "@/lib/units/compatibility";
import type {
  MatrixLine,
  MatrixOrder,
  MatrixWeightUnit,
  OperationalMatrixData,
} from "@/types/operational-matrix";
import type { UserRole } from "@/types/auth";

function numberOr(value: unknown, fallback = 0) {
  const parsed = Number(value);
  return Number.isFinite(parsed) ? parsed : fallback;
}

function snapshotText(snapshot: unknown, key: string) {
  if (!snapshot || typeof snapshot !== "object") return null;
  const value = (snapshot as Record<string, unknown>)[key];
  return typeof value === "string" && value.trim() ? value : null;
}

function normalizedUnitLabel(value: unknown) {
  return String(value ?? "")
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase()
    .replace(/[^a-z0-9@]+/g, " ")
    .trim();
}

function findWeightUnit(
  units: MatrixWeightUnit[],
  ...labels: unknown[]
) {
  for (const label of labels) {
    const candidate = normalizedUnitLabel(label);
    if (!candidate) continue;
    const unit = units.find((option) =>
      [option.code, option.name, option.symbol]
        .map(normalizedUnitLabel)
        .includes(candidate),
    );
    if (unit) return unit;
  }
  return undefined;
}

export async function getOperationalMatrixData(
  operationalDate: string,
  role: UserRole,
): Promise<OperationalMatrixData> {
  noStore();
  const supabase = await createSupabaseServerClient();
  if (!supabase)
    return { operationalDate, role, weightUnits: [], orders: [], lines: [] };

  const { data: orderData, error: orderError } = await supabase
    .from("qb_orders")
    .select(
      "id, customer_account_id, public_reference, status, updated_at, customer_notes, customer_snapshot, location_snapshot",
    )
    .eq("operational_date", operationalDate)
    .neq("status", "cancelado")
    .order("submitted_at", { ascending: true });
  if (orderError)
    throw new Error(`No se pudo cargar la matriz: ${orderError.message}`);

  const rawOrders = orderData ?? [];
  const orderIds = rawOrders.map((order) => String(order.id));
  if (!orderIds.length)
    return { operationalDate, role, weightUnits: [], orders: [], lines: [] };

  const [dayResult, itemsResult, preparationsResult, confirmationsResult] =
    await Promise.all([
      supabase
        .from("qb_operational_day_orders")
        .select("order_id, position, row_version")
        .in("order_id", orderIds),
      supabase
        .from("qb_operational_order_items")
        .select(
          "id, order_id, product_id, source_unit_id, product_presentation_id, base_unit_id, conversion_factor_to_base, source_label, base_unit_symbol, requested_quantity, base_quantity, customer_notes, row_version, physical_measurement_required",
        )
        .in("order_id", orderIds)
        .order("sort_order", { ascending: true }),
      supabase
        .from("qb_order_preparations")
        .select("id, order_id, status")
        .in("order_id", orderIds),
      supabase
        .from("qb_order_delivery_confirmations")
        .select("order_id, status")
        .in("order_id", orderIds),
    ]);
  for (const result of [
    dayResult,
    itemsResult,
    preparationsResult,
    confirmationsResult,
  ]) {
    if (result.error)
      throw new Error(`No se pudo cargar la matriz: ${result.error.message}`);
  }

  const itemRows = itemsResult.data ?? [];
  const itemIds = itemRows.map((item) => String(item.id));
  const physicalBases= itemIds.length ? await supabase.rpc("get_qb_matrix_physical_bases",{p_items:itemIds}) : {data:[],error:null};
  if(physicalBases.error)throw new Error("No se pudo comprobar la unidad física del pedido.");
  const physicalByItem=new Map<string,{unit_id:string;quantity:number|null}>((physicalBases.data??[]).map((row:{order_item_id:string;unit_id:string;quantity:number|null})=>[row.order_item_id,row]));

  const preparationIds = (preparationsResult.data ?? []).map((item) =>
    String(item.id),
  );
  const productIds = [...new Set(itemRows.map((item) => String(item.product_id)))];
  const consolidatedOriginalByProduct = new Map<string, number>();
  if (productIds.length && role !== "entregador") {
    const balancesResult = await supabase.rpc("get_qb_physical_inventory_balances", { p_products: productIds });
    if (!balancesResult.error && Array.isArray(balancesResult.data)) {
      for (const row of balancesResult.data as Array<{ product_id: string; quantity: number | string; basis: string }>) {
        if (row.basis === "original") {
          consolidatedOriginalByProduct.set(String(row.product_id), numberOr(row.quantity));
        }
      }
    }
  }
  const { data: productData, error: productError } = productIds.length
    ? await supabase.from("qb_operational_products")
        .select("id,name,stock_current,matrix_color,controls_actual_weight,category_name")
        .in("id", productIds)
    : { data: [], error: null };
  if (productError) throw new Error("No se pudo cargar el catálogo operativo.");
  const productsById = new Map((productData ?? []).map((product) => [String(product.id), product]));
  const itemsWithProducts = itemRows.map((item) => {
    const product = productsById.get(String(item.product_id));
    return {
      ...item,
      product: product
        ? { ...product, category: { name: product.category_name } }
        : null,
    };
  });
  const [
    preparationItemsResult,
    deliveryItemsResult,
    deliveryMovementsResult,
    unitsResult,
    unitDimensionsResult,
    presentationsResult,
  ] = await Promise.all([
    preparationIds.length
      ? supabase
          .from("qb_operational_preparation_items")
          .select(
            "id, preparation_id, order_item_id, actual_quantity, actual_base_quantity, display_unit_id, preparation_check, actual_weight_kg, actual_weight_value, actual_weight_unit_id, actual_weight_factor_to_kg, notes, row_version, prepared_at_line, prepared_by_name, origin_plan_confirmed, planned_pending_base_quantity, planned_external_base_quantity, planned_review_base_quantity, auto_completed_before_quantity",
          )
          .in("preparation_id", preparationIds)
      : Promise.resolve({ data: [], error: null }),
    itemIds.length
      ? supabase
          .from("qb_order_delivery_items")
          .select(
            "id, order_item_id, externally_sourced_quantity, externally_sourced_base_quantity, delivered_quantity, delivered_base_quantity, display_unit_id, delivery_check, actual_weight_kg, actual_weight_value, actual_weight_unit_id, actual_weight_factor_to_kg, delivery_note, row_version, delivered_at, delivered_by_profile:profiles!delivered_by(full_name), warehouse_used_base_quantity, pending_incoming_base_quantity, external_definitive_base_quantity, origin_review_base_quantity, source_origin_confirmed",
          )
          .in("order_item_id", itemIds)
      : Promise.resolve({ data: [], error: null }),
    orderIds.length
      ? supabase.from("qb_order_delivery_movements")
          .select("id,order_id,delivery_item_id,preparation_item_id,product_id,inventory_movement_id,delivered_base_quantity,warehouse_base_quantity,delivered_at,confirmation_version")
          .in("order_id", orderIds)
          .order("confirmation_version", { ascending: true })
          .order("delivered_at", { ascending: true })
      : Promise.resolve({ data: [], error: null }),
    supabase
      .from("qb_units")
      .select(
        "id, dimension_id, code, name, symbol, conversion_factor_to_base, is_active, sort_order",
      ),
    supabase.from("qb_unit_dimensions").select("id, code, is_active"),
    productIds.length
      ? supabase.from("qb_product_presentations")
          .select("id, product_id, base_unit_id, symbol, name, conversion_factor_to_base, allow_order, is_active")
          .in("product_id", productIds).eq("is_active", true).order("sort_order")
      : Promise.resolve({ data: [], error: null }),
  ]);
  const productSettingsResult = productIds.length
    ? role === "administrador"
      ? await supabase.from("qb_product_unit_settings")
        .select("product_id, base_unit_id, inventory_unit_id, base_inventory_unit_id, base_price_unit_id, base_sale_price")
        .in("product_id", productIds)
      : await supabase.from("qb_operational_product_unit_settings")
        .select("product_id, base_unit_id, inventory_unit_id, base_inventory_unit_id")
        .in("product_id", productIds)
    : { data: [], error: null };
  const allowedResult = role === "administrador" && productIds.length
    ? await supabase.from("qb_product_allowed_units").select("id,product_id,unit_id")
        .in("product_id", productIds).eq("usage_context", "pedido").eq("is_active", true)
    : { data: [], error: null };
  const preparationCostsResult = await supabase.from("qb_operational_preparation_costs")
    .select("order_item_id, provision_cost_unit")
    .in("order_item_id", itemIds);
  if (
    preparationItemsResult.error ||
    deliveryItemsResult.error ||
    deliveryMovementsResult.error ||
    allowedResult.error || productSettingsResult.error || preparationCostsResult.error ||
    unitsResult.error ||
    unitDimensionsResult.error || presentationsResult.error
  ) {
    throw new Error(
      `No se pudo cargar el detalle: ${
        preparationItemsResult.error?.message ??
        deliveryItemsResult.error?.message ??
        deliveryMovementsResult.error?.message ??
        allowedResult.error?.message ?? productSettingsResult.error?.message ?? preparationCostsResult.error?.message ??
        unitsResult.error?.message ??
        unitDimensionsResult.error?.message ?? presentationsResult.error?.message
      }`,
    );
  }

  const days = new Map(
    (dayResult.data ?? []).map((row) => [String(row.order_id), row]),
  );
  const preparations = new Map(
    (preparationsResult.data ?? []).map((row) => [String(row.order_id), row]),
  );
  const confirmations = new Map(
    (confirmationsResult.data ?? []).map((row) => [String(row.order_id), row]),
  );
  const prepItems = new Map(
    (preparationItemsResult.data ?? []).map((row) => [
      String(row.order_item_id),
      row,
    ]),
  );
  const deliveryItems = new Map(
    (deliveryItemsResult.data ?? []).map((row) => [
      String(row.order_item_id),
      row,
    ]),
  );
  const prepItemToOrderItem = new Map((preparationItemsResult.data ?? []).map((row) => [String(row.id), String(row.order_item_id)]));
  const deliveryMovementByItem = new Map((deliveryMovementsResult.data ?? []).flatMap((row) => {
    const deliveryItemId = row.delivery_item_id ? String(row.delivery_item_id) : prepItemToOrderItem.get(String(row.preparation_item_id));
    return deliveryItemId ? [[deliveryItemId, row] as const] : [];
  }));
  const deliveryMovementIds = (deliveryMovementsResult.data ?? []).map((row) => String(row.id));
  const { data: reconciliationData, error: reconciliationError } = deliveryMovementIds.length
    ? await supabase.from("qb_same_day_reconciliation_requests")
        .select("id,delivery_movement_id,classification,status,pending_quantity,reconciled_quantity")
        .in("delivery_movement_id", deliveryMovementIds)
    : { data: [], error: null };
  if (reconciliationError) throw new Error(`No se pudo cargar el estado de conciliación: ${reconciliationError.message}`);
  const reconciliationByDelivery = new Map((reconciliationData ?? []).map((row) => [String(row.delivery_movement_id), row]));
  const productSettings = new Map(
    (productSettingsResult.data ?? []).map((row) => [
      String(row.product_id),
      row,
    ]),
  );
  const preparationCosts = new Map(
    (preparationCostsResult.data ?? []).map((row) => [String(row.order_item_id), row.provision_cost_unit]),
  );
  const units = new Map(
    (unitsResult.data ?? []).map((row) => [String(row.id), row]),
  );
  const weightDimensionIds = new Set(
    (unitDimensionsResult.data ?? [])
      .filter((row) => row.code === "peso" && row.is_active)
      .map((row) => String(row.id)),
  );
  const weightUnits: MatrixWeightUnit[] = (unitsResult.data ?? [])
    .filter(
      (row) =>
        row.is_active && weightDimensionIds.has(String(row.dimension_id)),
    )
    .sort(
      (left, right) => numberOr(left.sort_order) - numberOr(right.sort_order),
    )
    .map((row) => ({
      id: String(row.id),
      code: String(row.code),
      name: String(row.name),
      symbol: String(row.symbol),
      kilograms: numberOr(row.conversion_factor_to_base),
    }))
    .filter((unit) => unit.kilograms > 0);

  const orders: MatrixOrder[] = rawOrders
    .map((order, index) => {
      const id = String(order.id);
      const day = days.get(id);
      const preparation = preparations.get(id);
      const customerName =
        snapshotText(order.customer_snapshot, "business_name") ??
        snapshotText(order.customer_snapshot, "responsible_name") ??
        "Cliente";
      const guestContact =
        snapshotText(order.customer_snapshot, "phone") ??
        snapshotText(order.customer_snapshot, "email") ??
        id;
      return {
        id,
        customerKey: order.customer_account_id
          ? `customer:${String(order.customer_account_id)}`
          : `guest:${customerName.toLocaleLowerCase("es")}:${guestContact.toLocaleLowerCase("es")}`,
        reference: String(order.public_reference),
        customerName,
        locationLabel:
          snapshotText(order.location_snapshot, "label") ??
          snapshotText(order.location_snapshot, "address"),
        customerNotes: String(order.customer_notes ?? ""),
        status: String(order.status),
        updatedAt: String(order.updated_at),
        position: numberOr(day?.position, index + 1),
        positionVersion: numberOr(day?.row_version),
        preparationStatus: preparation ? String(preparation.status) : null,
        deliveryStatus: confirmations.has(id)
          ? String(confirmations.get(id)?.status)
          : null,
      };
    })
    .sort((a, b) => a.position - b.position);

  const physicalDimensionIds = (unitDimensionsResult.data ?? [])
    .filter((dimension) => dimension.is_active && dimension.code !== "legacy_dump")
    .map((dimension) => String(dimension.id));
  const dimensionsById = new Map((unitDimensionsResult.data ?? []).map((dimension) => [String(dimension.id), String(dimension.code)]));

  const lines: MatrixLine[] = itemsWithProducts.map((item) => {
    const product = Array.isArray(item.product)
      ? item.product[0]
      : item.product;
    const categoryValue = (product as { category?: unknown } | null)?.category;
    const category = Array.isArray(categoryValue)
      ? categoryValue[0]
      : categoryValue;
    const prep = prepItems.get(String(item.id));
    const delivery = deliveryItems.get(String(item.id));
    const deliveryMovement = deliveryMovementByItem.get(String(item.id));
    const reconciliation = deliveryMovement ? reconciliationByDelivery.get(String(deliveryMovement.id)) : undefined;
    const preparedByName = (prep as { prepared_by_name?: unknown } | undefined)
      ?.prepared_by_name;
    const deliveredByValue = (
      delivery as { delivered_by_profile?: unknown } | undefined
    )?.delivered_by_profile;
    const deliveredBy = Array.isArray(deliveredByValue)
      ? deliveredByValue[0]
      : deliveredByValue;
    const physicalBasis=physicalByItem.get(String(item.id));
    const controlsActualWeight = physicalBasis
      ? dimensionsById.get(String(units.get(physicalBasis.unit_id)?.dimension_id)) === "peso"
      : Boolean((product as { controls_actual_weight?: unknown } | null)?.controls_actual_weight);
    const productSetting = productSettings.get(String(item.product_id));
    const priceSetting = productSetting && "base_price_unit_id" in productSetting && "base_sale_price" in productSetting ? productSetting : null;
    const priceUnit = priceSetting?.base_price_unit_id
      ? units.get(String(priceSetting.base_price_unit_id))
      : undefined;
    const weightPriceUnit = findWeightUnit(
      weightUnits,
      priceUnit?.code,
      priceUnit?.name,
      priceUnit?.symbol,
    );
    const priceUnitSymbol = priceUnit
      ? String(priceUnit.symbol ?? priceUnit.name ?? priceUnit.code ?? "") || null
      : null;
    const hasWeightBasedPrice = Boolean(
      priceUnitSymbol &&
        weightPriceUnit &&
        Number(priceSetting?.base_sale_price) > 0,
    );
    const requestedQuantity = numberOr(item.requested_quantity);
    const requestedBaseQuantity = numberOr(item.base_quantity);
    const baseUnit = units.get(String(item.base_unit_id));
    const sourceUnit = item.source_unit_id ? units.get(String(item.source_unit_id)) : undefined;
    const itemPresentation = item.product_presentation_id
      ? (presentationsResult.data ?? []).find((p) => String(p.id) === String(item.product_presentation_id))
      : undefined;
    const compatibility = evaluateStoredOrderLineCompatibility({
      requestedQuantity,
      requestedBaseQuantity: item.base_quantity == null ? null : requestedBaseQuantity,
      storedFactor: item.conversion_factor_to_base == null ? null : numberOr(item.conversion_factor_to_base),
      storedPhysicalMeasurementRequired: Boolean(item.physical_measurement_required),
      sourceLabel: String(item.source_label),
      baseUnitSymbol: String(item.base_unit_symbol),
      baseUnit,
      sourceUnit,
      presentationId: item.product_presentation_id ? String(item.product_presentation_id) : null,
      presentation: itemPresentation,
      controlsActualWeight,
      allUnits: unitsResult.data ?? [],
      dimensionsById,
    });
    const basePerSourceQuantity = compatibility.basePerSourceQuantity;
    const physicalMeasurementRequired = compatibility.physicalMeasurementRequired;
    const requestedConversionValid = compatibility.valid;
    const inventoryId = productSetting
      ? String(productSetting.base_inventory_unit_id ?? productSetting.inventory_unit_id ?? productSetting.base_unit_id ?? "")
      : "";
    const inventoryUnit = units.get(inventoryId);
    const legacyKgInventory = inventoryUnit?.symbol.trim().toUpperCase() === "KG" &&
      Number(inventoryUnit.conversion_factor_to_base) === 1 &&
      (unitDimensionsResult.data ?? []).some((dimension) => dimension.id === inventoryUnit.dimension_id && dimension.code === "legacy_dump");
    const physicalKg = weightUnits.find((unit) => unit.code === "kg" && unit.kilograms === 1);
    const normalizedSourceLabel = normalizeUnitToken(item.source_label);
    const allowedHistoricalOptions = (allowedResult.data ?? [])
      .filter((allowed) => allowed.product_id === item.product_id && allowed.unit_id)
      .map((allowed) => {
        const unit = units.get(String(allowed.unit_id));
        return { id: String(allowed.id), label: String(unit?.symbol ?? "") };
      })
      .filter((option) => normalizeUnitToken(option.label) === normalizedSourceLabel);
    const fallbackUnitOption = sourceUnit && normalizeUnitToken(sourceUnit.symbol) === normalizedSourceLabel
      ? [{ id: String(sourceUnit.id), label: String(sourceUnit.symbol) }]
      : (unitsResult.data ?? [])
          .filter((unit) => unit.is_active && normalizeUnitToken(unit.symbol) === normalizedSourceLabel)
          .slice(0, 1)
          .map((unit) => ({ id: String(unit.id), label: String(unit.symbol) }));
    const historicalOptions = role !== "administrador" || requestedConversionValid || compatibility.repairMode === null
      ? undefined
      : (allowedHistoricalOptions.length ? allowedHistoricalOptions : fallbackUnitOption);
    const preparationCheck = Boolean(prep?.preparation_check);
    const rawPreparedQuantity = numberOr(prep?.actual_quantity);
    const preparedQuantity = rawPreparedQuantity;
    const preparationActualWeightKg = prep?.actual_weight_kg == null
      ? null : numberOr(prep.actual_weight_kg);
    const deliveryCheck = Boolean(delivery?.delivery_check);
    const rawDeliveredQuantity = numberOr(delivery?.delivered_quantity);
    const deliveredQuantity = rawDeliveredQuantity;
    const rawDeliveryWeight =
      delivery?.actual_weight_kg === null ||
      typeof delivery?.actual_weight_kg === "undefined"
        ? null
        : numberOr(delivery.actual_weight_kg);
    const deliveryActualWeightKg = rawDeliveryWeight;
    const storedDeliveryOrigin = Boolean(delivery && (
      delivery.source_origin_confirmed ||
      numberOr(delivery.warehouse_used_base_quantity) > 0 ||
      numberOr(delivery.pending_incoming_base_quantity) > 0 ||
      numberOr(delivery.external_definitive_base_quantity) > 0 ||
      numberOr(delivery.origin_review_base_quantity) > 0
    ));
    const deliveryOrigin = resolveDeliveryOrigin({
      persisted: storedDeliveryOrigin,
      persistedOrigin: {
        warehouse: numberOr(delivery?.warehouse_used_base_quantity),
        pendingToday: numberOr(delivery?.pending_incoming_base_quantity),
        externalDefinitive: numberOr(delivery?.external_definitive_base_quantity),
        review: numberOr(delivery?.origin_review_base_quantity),
      },
      legacyDeliveredBaseQuantity: numberOr(delivery?.delivered_base_quantity),
      preparationOrigin: {
        warehouse: numberOr(prep?.actual_base_quantity),
        pendingToday: numberOr(prep?.planned_pending_base_quantity),
        externalDefinitive: numberOr(prep?.planned_external_base_quantity),
        review: numberOr(prep?.planned_review_base_quantity,
          Math.max(requestedBaseQuantity - numberOr(prep?.actual_base_quantity)
            - numberOr(prep?.planned_pending_base_quantity)
            - numberOr(prep?.planned_external_base_quantity), 0)),
      },
    });
    return {
      orderItemId: String(item.id),
      orderId: String(item.order_id),
      productId: String(item.product_id),
      productName: String(
        (product as { name?: unknown } | null)?.name ?? "Producto",
      ),
      stockCurrent: physicalBasis ? Number(physicalBasis.quantity??0) : (
        consolidatedOriginalByProduct.get(String(item.product_id)) ?? numberOr(
          (product as { stock_current?: unknown } | null)?.stock_current,
        )
      ),
      productColor:
        String(
          (product as { matrix_color?: unknown } | null)?.matrix_color ?? "",
        ) || null,
      controlsActualWeight,
      physicalMeasurementRequired,
      categoryName: String(
        (category as { name?: unknown } | null)?.name ?? "Sin categoría",
      ),
      sourceLabel: String(item.source_label),
      sourceUnitId: item.source_unit_id ? String(item.source_unit_id) : null,
      presentationId: item.product_presentation_id ? String(item.product_presentation_id) : null,
      quantityUnits: requestedConversionValid
        ? quantityUnitOptions(item, unitsResult.data ?? [], presentationsResult.data ?? [], physicalDimensionIds)
        : [{ id: "original", label: String(item.source_label), sourceQuantity: 1 }],
      baseUnitId: String(item.base_unit_id),
      inventoryBaseUnitId: physicalBasis?.unit_id ?? (legacyKgInventory && physicalKg && physicalKg.id === item.base_unit_id
        ? physicalKg.id : inventoryId || null),
      historicalOptions,
      incompatibilityReason: compatibility.reason,
      incompatibilitySolution: compatibility.solutionHint,
      historicalRepairMode: compatibility.repairMode,
      baseUnitSymbol: String(item.base_unit_symbol),
      baseWeightFactorToKg: compatibility.baseWeightFactorToKg ?? weightUnits.find((unit) => unit.id === item.base_unit_id)?.kilograms ?? null,
      priceUnitSymbol,
      baseSalePrice:
        priceSetting?.base_sale_price !== null &&
        typeof priceSetting?.base_sale_price !== "undefined"
          ? numberOr(priceSetting.base_sale_price)
          : null,
      basePriceUnitId: priceSetting?.base_price_unit_id
        ? String(priceSetting.base_price_unit_id)
        : null,
      hasWeightBasedPrice,
      provisionCostUnit:
        preparationCosts.get(String(item.id)) !== null &&
        typeof preparationCosts.get(String(item.id)) !== "undefined"
          ? numberOr(preparationCosts.get(String(item.id)))
          : null,
      requestedQuantity,
      requestedBaseQuantity,
      basePerSourceQuantity,
      requestedConversionValid,
      requestedNote: String(item.customer_notes ?? ""),
      requestedVersion: numberOr(item.row_version),
      preparedQuantity,
      preparedBaseQuantity: numberOr(prep?.actual_base_quantity),
      preparationDisplayUnitId: String(prep?.display_unit_id ?? "original"),
      preparationCheck,
      preparationAutoFillPreviousQuantity: prep?.auto_completed_before_quantity == null
        ? null
        : numberOr(prep.auto_completed_before_quantity),
      preparationAutoFillRequested: false,
      preparationAutoFillResetRequested: false,
      preparationActualWeightKg,
      preparationActualWeightValue: prep?.actual_weight_value == null ? null : numberOr(prep.actual_weight_value),
      preparationActualWeightUnitId: prep?.actual_weight_unit_id ? String(prep.actual_weight_unit_id) : null,
      preparationActualWeightUnitSymbol: prep?.actual_weight_unit_id ? String(units.get(String(prep.actual_weight_unit_id))?.symbol ?? "") || null : null,
      preparationActualWeightFactorToKg: prep?.actual_weight_factor_to_kg == null ? null : numberOr(prep.actual_weight_factor_to_kg),
      preparationNote: String(prep?.notes ?? ""),
      originPlanConfirmed: Boolean(prep?.origin_plan_confirmed),
      plannedPendingBaseQuantity: numberOr(prep?.planned_pending_base_quantity),
      plannedExternalBaseQuantity: numberOr(prep?.planned_external_base_quantity),
      plannedReviewBaseQuantity: numberOr(prep?.planned_review_base_quantity,
        prep?.origin_plan_confirmed ? 0 : Math.max(requestedBaseQuantity - numberOr(prep?.actual_base_quantity), 0)),
      preparationVersion: numberOr(prep?.row_version),
      preparedBy: String(preparedByName ?? "") || null,
      preparedAt: prep?.prepared_at_line ? String(prep.prepared_at_line) : null,
      externalQuantity: numberOr(delivery?.externally_sourced_quantity),
      externalBaseQuantity: numberOr(delivery?.externally_sourced_base_quantity),
      deliveredQuantity,
      deliveredBaseQuantity: numberOr(delivery?.delivered_base_quantity),
      deliveryDisplayUnitId: String(
        delivery?.display_unit_id ?? prep?.display_unit_id ?? "original",
      ),
      deliveryCheck,
      deliveryActualWeightKg,
      deliveryActualWeightValue: delivery?.actual_weight_value == null ? null : numberOr(delivery.actual_weight_value),
      deliveryActualWeightUnitId: delivery?.actual_weight_unit_id ? String(delivery.actual_weight_unit_id) : null,
      deliveryActualWeightUnitSymbol: delivery?.actual_weight_unit_id ? String(units.get(String(delivery.actual_weight_unit_id))?.symbol ?? "") || null : null,
      deliveryActualWeightFactorToKg: delivery?.actual_weight_factor_to_kg == null ? null : numberOr(delivery.actual_weight_factor_to_kg),
      deliveryNote: String(delivery?.delivery_note ?? ""),
      deliveryWarehouseBaseQuantity: deliveryOrigin.warehouse,
      deliveryPendingBaseQuantity: deliveryOrigin.pendingToday,
      deliveryExternalBaseQuantity: deliveryOrigin.externalDefinitive,
      deliveryReviewBaseQuantity: deliveryOrigin.review,
      deliverySourceConfirmed: Boolean(delivery?.source_origin_confirmed),
      deliveryVersion: numberOr(delivery?.row_version),
      deliveredBy:
        String(
          (deliveredBy as { full_name?: unknown } | null)?.full_name ?? "",
        ) || null,
      deliveredAt: delivery?.delivered_at
        ? String(delivery.delivered_at)
        : null,
      deliveryMovementId: deliveryMovement ? String(deliveryMovement.id) : null,
      reconciliation: reconciliation ? {
        id: String(reconciliation.id),
        classification: String(reconciliation.classification) as "pending" | "external_definitive" | "review",
        status: String(reconciliation.status) as "pending" | "partial" | "reconciled" | "external_definitive" | "review" | "cancelled",
        pendingQuantity: numberOr(reconciliation.pending_quantity),
        reconciledQuantity: numberOr(reconciliation.reconciled_quantity),
      } : null,
    };
  });
  const observations=["administrador","supervisor","inventario"].includes(role) ? await getCommercialPurchaseObservations([...new Set(lines.map(line=>line.productId))]) : [];
  return { operationalDate, role, weightUnits, orders, lines:lines.map(line=>({...line,
    previousPurchaseEstimate:line.physicalMeasurementRequired ? previousPurchaseEstimate(observations,line.productId,line.sourceLabel,line.requestedQuantity,line.baseUnitId) : null})) };
}
