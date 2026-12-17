import type { UserRole } from "@/types/auth";

export type MatrixStage = "pedido" | "preparacion" | "entrega" | "resumen";

export type MatrixWeightUnit = {
  id: string;
  code: string;
  name: string;
  symbol: string;
  kilograms: number;
};

export type MatrixQuantityUnit = {
  id: string;
  label: string;
  /** One selected unit expressed in the order's original unit. */
  sourceQuantity: number;
};

export type MatrixOrder = {
  id: string;
  customerKey: string;
  reference: string;
  customerName: string;
  locationLabel: string | null;
  customerNotes: string;
  status: string;
  updatedAt: string;
  position: number;
  positionVersion: number;
  preparationStatus: string | null;
  deliveryStatus: string | null;
};

export type MatrixLine = {
  orderItemId: string;
  orderId: string;
  productId: string;
  productName: string;
  stockCurrent: number;
  productColor: string | null;
  controlsActualWeight: boolean;
  categoryName: string;
  sourceLabel: string;
  previousPurchaseEstimate?: {quantity:number;date:string} | null;
  sourceUnitId?: string | null;
  presentationId?: string | null;
  quantityUnits: MatrixQuantityUnit[];
  /** Canonical unit captured for the requested base quantity. */
  baseUnitId: string;
  /** Current unit that stock_current is stored in. Null means it is unknown. */
  inventoryBaseUnitId: string | null;
  baseUnitSymbol: string;
  /** Commercial quantity has no known physical factor and requires a measured weight per operation. */
  physicalMeasurementRequired?: boolean;
  baseWeightFactorToKg?: number | null;
  priceUnitSymbol: string | null;
  baseSalePrice: number | null;
  basePriceUnitId: string | null;
  hasWeightBasedPrice: boolean;
  provisionCostUnit: number | null;
  requestedQuantity: number;
  requestedBaseQuantity: number;
  /** Canonical base quantity for one unit in the order's source unit. */
  basePerSourceQuantity: number;
  /** False when stored order quantity/factor snapshots disagree or are incomplete. */
  requestedConversionValid: boolean;
  historicalOptions?: { id: string; label: string }[];
  /** Exact operator-facing explanation when the stored conversion is invalid. */
  incompatibilityReason?: string | null;
  /** Suggested administrative solution for an invalid stored conversion. */
  incompatibilitySolution?: string | null;
  /** Audited repair available for a historical line. */
  historicalRepairMode?: "known_conversion" | "deferred_weight" | null;
  requestedNote: string;
  requestedVersion: number;
  preparedQuantity: number;
  preparedBaseQuantity: number;
  preparationDisplayUnitId: string;
  preparationCheck: boolean;
  /** Previous quantity captured by the server when a check auto-filled this line. */
  preparationAutoFillPreviousQuantity: number | null;
  /** Transient intent persisted by the preparation RPC. */
  preparationAutoFillRequested: boolean;
  preparationAutoFillResetRequested: boolean;
  preparationActualWeightKg: number | null;
  preparationActualWeightValue: number | null;
  preparationActualWeightUnitId: string | null;
  preparationActualWeightUnitSymbol: string | null;
  preparationActualWeightFactorToKg: number | null;
  preparationNote: string;
  originPlanConfirmed: boolean;
  plannedPendingBaseQuantity: number;
  plannedExternalBaseQuantity: number;
  plannedReviewBaseQuantity: number;
  preparationVersion: number;
  preparedBy: string | null;
  preparedAt: string | null;
  externalQuantity: number;
  externalBaseQuantity: number;
  deliveredQuantity: number;
  deliveredBaseQuantity: number;
  deliveryDisplayUnitId: string;
  deliveryCheck: boolean;
  deliveryActualWeightKg: number | null;
  deliveryActualWeightValue: number | null;
  deliveryActualWeightUnitId: string | null;
  deliveryActualWeightUnitSymbol: string | null;
  deliveryActualWeightFactorToKg: number | null;
  deliveryNote: string;
  deliveryWarehouseBaseQuantity: number;
  deliveryPendingBaseQuantity: number;
  deliveryExternalBaseQuantity: number;
  deliveryReviewBaseQuantity: number;
  deliverySourceConfirmed: boolean;
  deliveryVersion: number;
  deliveredBy: string | null;
  deliveredAt: string | null;
  deliveryMovementId: string | null;
  reconciliation: {
    id: string;
    classification: "pending" | "external_definitive" | "review";
    status: "pending" | "partial" | "reconciled" | "external_definitive" | "review" | "cancelled";
    pendingQuantity: number;
    reconciledQuantity: number;
  } | null;
};

export type OperationalMatrixData = {
  operationalDate: string;
  role: UserRole;
  weightUnits: MatrixWeightUnit[];
  orders: MatrixOrder[];
  lines: MatrixLine[];
};
