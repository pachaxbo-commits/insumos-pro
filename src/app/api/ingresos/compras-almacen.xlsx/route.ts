import { calculatedPurchaseReference, measuredPurchaseReference, purchaseReferenceSource } from "@/lib/warehouse-purchases/model";

import ExcelJS from "exceljs";
import type { NextRequest } from "next/server";

import { requireRoleAccess } from "@/lib/auth/session";
import { todayInBolivia } from "@/lib/date-time";
import { getWarehousePurchases } from "@/lib/warehouse-purchases/data";

export const dynamic = "force-dynamic";
export const runtime = "nodejs";

export async function GET(request: NextRequest) {
  const auth = await requireRoleAccess("/ingresos/compras-almacen");
  if (auth.user.role !== "administrador") {
    return new Response("La exportación de importes de compras está disponible solo para Administración.", { status: 403 });
  }
  const supplied = request.nextUrl.searchParams.get("date");
  const date = supplied && /^\d{4}-\d{2}-\d{2}$/.test(supplied) ? supplied : todayInBolivia();
  const { catalog, rows, expenses, error } = await getWarehousePurchases(date, auth.user.role!);
  if (error) return new Response("No se pudo cargar la hoja de compras.", { status: 503 });

  const units = new Map(catalog.qbUnits.map((unit) => [unit.id, unit.name]));
  const physicalUnits = catalog.qbUnits.map((unit) => ({ id: unit.id, dimensionId: unit.dimension_id,
    dimensionCode: catalog.qbUnitDimensions.find((dimension) => dimension.id === unit.dimension_id)?.code ?? "",
    factorToBase: Number(unit.conversion_factor_to_base), isActive: unit.is_active }));
  const presentations = catalog.qbProductPresentations.map((item) => ({ id: item.id, productId: item.product_id,
    baseUnitId: item.base_unit_id, conversionFactorToBase: Number(item.conversion_factor_to_base), isActive: item.is_active, allowPurchase: item.allow_purchase }));
  const book = new ExcelJS.Workbook();
  const sheet = book.addWorksheet("Compras almacén");
  sheet.addRow(["QB INSUMOS · HOJA DE COMPRAS PARA ALMACÉN"]);
  sheet.addRow(["Fecha", date]);
  sheet.addRow([]);
  sheet.columns = [
    { key: "number", width: 7 }, { key: "description", width: 35 },
    { key: "unit", width: 21 }, { key: "quantity", width: 12 },
    { key: "purchaseUnitPrice", width: 16 }, { key: "total", width: 16 },
    { key: "referenceUnit", width: 21 }, { key: "referencePrice", width: 20 },
    { key: "notes", width: 45 }, { key: "status", width: 15 },
    { key: "referenceOrigin", width: 24 }, { key: "informativeReference", width: 30 },
    {key:"physicalQuantity",width:20},{key:"physicalUnit",width:18},
    {key:"documentedWeight",width:20},{key:"documentedWeightUnit",width:20},{key:"documentedKg",width:20},{key:"physicalCost",width:22},
  ];
  sheet.addRow(["N°", "Descripción", "Ud compra", "Cant.", "PU compra", "Total Bs", "Unidad referencia", "Precio referencial", "Observaciones", "Estado", "Origen referencia guardada", "Referencia informativa (configuración actual)","Cantidad física recibida","Unidad inventario","Peso documentado original","Unidad peso documentado","KG documentados (sin saldo)","Costo por unidad inventario"]);
  rows.forEach((row, index) => {
    const mapping = catalog.qbProductAllowedUnits.find((item) => item.id === row.allowedUnitId && item.product_id === row.productId);
    const informative = row.actualBaseQuantityRecorded || row.sourceKind === "commercial_unmeasured"
      ? measuredPurchaseReference(row.unitPrice === null ? "" : String(row.unitPrice), String(row.quantity),
        row.actualBaseQuantityRecorded ? String(row.baseQuantity) : "", physicalUnits.find((unit) => unit.id === row.baseUnitId),
        physicalUnits.find((unit) => unit.id === row.referenceUnitId))
      : calculatedPurchaseReference(row.unitPrice === null ? "" : String(row.unitPrice),
      purchaseReferenceSource(row.productId, mapping ? { unitId: mapping.unit_id, presentationId: mapping.presentation_id, isActive: mapping.is_active } : undefined, physicalUnits, presentations),
      physicalUnits.find((unit) => unit.id === row.referenceUnitId));
    sheet.addRow([
    index + 1, row.productName, row.unitLabel, row.quantity, row.unitPrice,
    row.total ?? "", row.referenceUnitId ? units.get(row.referenceUnitId) ?? "" : "", row.referencePrice,
    row.notes, row.status, row.referencePriceOrigin ?? "Sin origen registrado", informative,
    row.actualBaseQuantityRecorded ? row.baseQuantity : null, row.baseUnitSymbol,
    row.documentedWeightValue ?? null,row.documentedWeightUnitSymbol ?? null,row.documentedWeightKilograms ?? null,
    row.actualBaseQuantityRecorded && row.baseQuantity > 0 && row.total !== null ? row.total / row.baseQuantity : null,
  ]);
  });
  sheet.addRow(["", "TOTAL", "", "", "", rows.reduce((sum, row) => sum + (row.total ?? 0), 0)]);
  sheet.addRow([]);
  sheet.addRow(["GASTOS OPERATIVOS"]);
  sheet.addRow(["N°", "Concepto", "", "", "", "Importe Bs"]);
  expenses.forEach((expense, index) => sheet.addRow([index + 1, expense.concept, "", "", "", expense.amount]));
  const expensesTotalRow = sheet.addRow(["", "SUBTOTAL GASTOS OPERATIVOS", "", "", "", expenses.reduce((sum, expense) => sum + expense.amount, 0)]);
  const merchandiseSubtotal = rows.reduce((sum, row) => sum + (row.total ?? 0), 0);
  sheet.addRow(["", "SUBTOTAL MERCADERÍA", "", "", "", merchandiseSubtotal]);
  sheet.addRow(["", "TOTAL EGRESOS", "", "", "", merchandiseSubtotal + expenses.reduce((sum, expense) => sum + expense.amount, 0)]);
  sheet.getColumn(4).numFmt = "#,##0.######";
  for (const index of [5, 6, 8, 12, 18]) sheet.getColumn(index).numFmt = '"Bs "#,##0.00';
  sheet.autoFilter = { from: { row: 4, column: 1 }, to: { row: Math.max(4, rows.length + 4), column: 18 } };
  sheet.getRow(4).font = { bold: true };
  expensesTotalRow.font = { bold: true };
  sheet.lastRow!.font = { bold: true };
  sheet.getRow(1).font = { bold: true, size: 14 };
  sheet.getColumn(9).alignment = { wrapText: true, vertical: "top" };
  sheet.pageSetup.fitToPage = true;
  sheet.pageSetup.fitToWidth = 1;
  const buffer = await book.xlsx.writeBuffer();
  return new Response(new Uint8Array(buffer), {
    headers: {
      "Cache-Control": "private, no-store",
      "Content-Disposition": `attachment; filename="qb-compras-almacen-${date}.xlsx"`,
      "Content-Type": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
    },
  });
}
